# frozen_string_literal: true

require "json"

require_relative "base"
require_relative "free_form_hash"

module Claricle
  module Models
    # Inspections and conversions own a frozen copy of each JSON metadata hash.
    # `field` names the attribute in a refusal (`meta`, `loss[0]`).
    module Metadata
      META_MAX_DEPTH = ::JSON::State.new.max_nesting - 1
      META_SCALARS = [::Integer, ::Float, ::TrueClass, ::FalseClass, ::NilClass].freeze
      CopyContext = Data.define(:pending, :copies, :field)
      private_constant :META_MAX_DEPTH, :META_SCALARS, :CopyContext

      private

      def unwrap_meta(value)
        core_instance?(value, FreeFormHash) ? value.value : value
      end

      # Copies iteratively so cycles terminate and over-deep graphs stop
      # at JSON's own nesting boundary. The canonical copy is also the
      # graph later stored, so validation and storage cannot observe
      # different virtual views.
      def canonical_meta(value, field = "meta")
        return if value.nil?

        copy = copy_meta_graph(value, field)
        JSON.generate({ "meta" => copy })
        copy
      rescue JSON::JSONError => e
        refuse(field, "values JSON can render", e.message)
      end

      def copy_meta_graph(root, field)
        refuse_meta(root, field) unless core_instance?(root, ::Hash)

        copies = {}.compare_by_identity
        copy = new_container(root, field)
        copies[root] = copy
        pending = [[root, copy, 1]]
        context = CopyContext.new(pending, copies, field)
        populate_meta_copy(context) until pending.empty?
        copies.each_value(&:freeze)
        copy
      end

      def populate_meta_copy(context)
        source, target, depth = context.pending.pop
        return populate_hash(source, target, context, depth) if core_instance?(source, ::Hash)

        each_array(source) do |item|
          target << copy_meta_value(item, context, depth + 1)
        end
      end

      def populate_hash(source, target, context, depth)
        field = context.field
        work = CoreCall.call(::Object, :dup, source)
        until CoreCall.call(::Hash, :empty?, work)
          key, item = CoreCall.call(::Hash, :shift, work)
          refuse_meta(key, field) unless core_instance?(key, ::String)

          target[canonical_meta_key(key, field)] = copy_meta_value(item, context, depth + 1)
        end
        source_size = CoreCall.call(::Hash, :size, source)
        refuse_meta(source, field) unless source_size == CoreCall.call(::Hash, :size, target)
      end

      def canonical_meta_key(key, field)
        CoreCall.call(::String, :encode, key, Encoding::UTF_8).freeze
      rescue EncodingError => e
        refuse(field, "UTF-8 String keys", e.message)
      end

      def copy_meta_value(value, context, depth)
        return ::String.new(value).freeze if core_instance?(value, ::String)
        return value if META_SCALARS.include?(class_of(value))
        return refuse_meta(value, context.field) unless core_instance?(value, ::Hash) || core_instance?(value, ::Array)

        copy_meta_container(value, context, depth)
      end

      def copy_meta_container(value, context, depth)
        refuse_meta_depth(context.field) if depth > META_MAX_DEPTH
        return context.copies[value] if context.copies.key?(value)

        new_container(value, context.field).tap do |copy|
          context.copies[value] = copy
          context.pending << [value, copy, depth]
        end
      end

      def new_container(source, field)
        return [] if core_instance?(source, ::Array)

        refuse_meta(source, field) if CoreCall.call(::Hash, :compare_by_identity?, source)
        {}
      end

      # A Symbol names itself; any other value is reported by its class,
      # whose own `inspect` may not be safe to call.
      def refuse_meta(value, field)
        got = class_of(value)
        got = "#{got} #{CoreCall.call(::Symbol, :inspect, value)}" if got == ::Symbol
        refuse(field, "core JSON values under String keys", got)
      end

      def refuse_meta_depth(field)
        refuse(field, "values JSON can render", "nesting exceeds #{META_MAX_DEPTH}")
      end
    end

    private_constant :Metadata
  end
end
