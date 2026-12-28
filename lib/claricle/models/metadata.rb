# frozen_string_literal: true

require "json"

require_relative "base"
require_relative "free_form_hash"

module Claricle
  module Models
    # Inspections and conversions own a frozen copy of each JSON metadata hash.
    module Metadata
      META_MAX_DEPTH = ::JSON::State.new.max_nesting - 1
      META_SCALARS = [::Integer, ::Float, ::TrueClass, ::FalseClass, ::NilClass].freeze
      private_constant :META_MAX_DEPTH, :META_SCALARS

      private

      def unwrap_meta(value)
        core_instance?(value, FreeFormHash) ? value.value : value
      end

      # Copies iteratively so cycles terminate and over-deep graphs stop
      # at JSON's own nesting boundary. The canonical copy is also the
      # graph later stored, so validation and storage cannot observe
      # different virtual views.
      def canonical_meta(value)
        return if value.nil?

        copy = copy_meta_graph(value)
        JSON.generate({ "meta" => copy })
        copy
      rescue JSON::JSONError => e
        refuse("meta", "values JSON can render", e.message)
      end

      def copy_meta_graph(root)
        refuse_meta(root) unless core_instance?(root, ::Hash)

        copies = {}.compare_by_identity
        copy = new_container(root)
        copies[root] = copy
        pending = [[root, copy, 1]]
        populate_meta_copy(pending, copies) until pending.empty?
        copies.each_value(&:freeze)
        copy
      end

      def populate_meta_copy(pending, copies)
        source, target, depth = pending.pop
        return populate_hash(source, target, pending, copies, depth) if core_instance?(source, ::Hash)

        each_array(source) do |item|
          target << copy_meta_value(item, pending, copies, depth + 1)
        end
      end

      def populate_hash(source, target, pending, copies, depth)
        work = CoreCall.call(::Object, :dup, source)
        until CoreCall.call(::Hash, :empty?, work)
          key, item = CoreCall.call(::Hash, :shift, work)
          refuse_meta(key) unless core_instance?(key, ::String)

          target[canonical_meta_key(key)] = copy_meta_value(item, pending, copies, depth + 1)
        end
        source_size = CoreCall.call(::Hash, :size, source)
        refuse_meta(source) unless source_size == CoreCall.call(::Hash, :size, target)
      end

      def canonical_meta_key(key)
        CoreCall.call(::String, :encode, key, Encoding::UTF_8).freeze
      rescue EncodingError => e
        refuse("meta", "UTF-8 String keys", e.message)
      end

      def copy_meta_value(value, pending, copies, depth)
        return ::String.new(value).freeze if core_instance?(value, ::String)
        return value if META_SCALARS.include?(class_of(value))
        return refuse_meta(value) unless core_instance?(value, ::Hash) || core_instance?(value, ::Array)

        refuse_meta_depth if depth > META_MAX_DEPTH
        return copies[value] if copies.key?(value)

        new_container(value).tap do |copy|
          copies[value] = copy
          pending << [value, copy, depth]
        end
      end

      def new_container(source)
        return [] if core_instance?(source, ::Array)

        refuse_meta(source) if CoreCall.call(::Hash, :compare_by_identity?, source)
        {}
      end

      def refuse_meta(value)
        got = class_of(value)
        refuse("meta", "core JSON values under String keys", got)
      end

      def refuse_meta_depth
        refuse("meta", "values JSON can render", "nesting exceeds #{META_MAX_DEPTH}")
      end
    end

    private_constant :Metadata
  end
end
