# frozen_string_literal: true

require "lutaml/model"

require_relative "base"
require_relative "metadata"
# Only the vocabulary, not the classifier: `../lossiness` pulls in the whole
# `Lossiness` scanner and, through `detector.rb`, REXML -- measured, a caller
# that only wants this result model to round-trip JSON was paying for that.
# `lossiness/levels` requires nothing else.
require_relative "../lossiness/levels"

# Nested `module Claricle` / `module Models`, never the compact
# `module Claricle::Models`. Measured: the compact form leaves `Claricle` out of
# Module.nesting, so the unqualified `Lossiness` below raises
# `NameError: uninitialized constant Claricle::Models::Conversion::Lossiness`.
# Reproduce with:
#   ruby -e 'module A; module B; end; end; module A::B; p Module.nesting; end'
module Claricle
  module Models
    # Holds bytes lutaml must not try to render.
    #
    # `Models::Base#own_string` runs `JSON.generate` over every String
    # attribute at seal time (base.rb:466-475, reached from freeze_attributes
    # at base.rb:448-458), so a `:string` attribute REFUSES binary content --
    # measured, `ValidationError: content expects a String JSON can render, got
    # "\xFF" from ASCII-8BIT to UTF-8`. Excluding the attribute from the
    # key_value mapping does not help: the check is on the stored String, not
    # on what gets rendered. So the value is stored wrapped, where
    # freeze_attributes does not reach it.
    class BinaryContent < Lutaml::Model::Type::Value
      def self.cast(value, _options = {})
        return value if Lutaml::Model::Utils.uninitialized?(value)
        return nil if value.nil?
        return value if value.instance_of?(self)

        refuse(value) unless value.instance_of?(::String)

        wrap(::String.new(value).freeze)
      end

      # `allocate`, not `new`: `Type::Value#initialize` calls `self.class.cast`
      # (lutaml-model-0.8.22/lib/lutaml/model/type/value.rb:52), so building
      # the wrapper through the constructor recurses to SystemStackError --
      # measured. Reproduce with:
      #   ruby -e 'c = Class.new(Lutaml::Model::Type::Value) do
      #              def self.cast(v, _o = {}) = new(v)
      #            end; c.cast("x")'
      # The String is copied before freezing, so this does not take the
      # caller's own String away from them -- the reason base.rb:445 dups.
      def self.wrap(frozen_bytes)
        allocate.tap do |wrapper|
          wrapper.instance_variable_set(:@value, frozen_bytes)
          wrapper.freeze
        end
      end
      private_class_method :wrap

      def self.serialize(value)
        value.nil? ? nil : cast(value)
      end

      def self.refuse(value)
        raise Lutaml::Model::ValidationError,
              [TypeError.new("content expects a String, got #{value.class}")]
      end
      private_class_method :refuse
    end

    # One conversion's result. `lossiness` is decided per conversion from what
    # the source contains (D23), never from a table of edges.
    class Conversion < Base
      include Metadata

      LOSSINESS_LEVELS = Lossiness::LEVELS

      attribute :source_path, :string
      attribute :source_format, :string, required: true
      attribute :target_format, :string, required: true
      attribute :lossiness, :string, values: LOSSINESS_LEVELS, required: true
      attribute :loss, FreeFormHash, collection: true
      attribute :output_path, :string
      attribute :content, BinaryContent

      key_value do
        map "source_path", to: :source_path
        map "source_format", to: :source_format
        map "target_format", to: :target_format
        map "lossiness", to: :lossiness
        # `[]` ("nothing lost") must survive a round trip; nil ("no report")
        # stays absent.
        map "loss", to: :loss, render_empty: true
        map "output_path", to: :output_path
        # `content` is deliberately unmapped: the bytes are an in-memory
        # payload, not part of the document. Measured -- an attribute absent
        # from an explicit key_value block is excluded from to_json, to_yaml
        # and to_hash alike, and a "content" key in an incoming document is
        # ignored rather than resurrected.
        #
        # It is also OPTIONAL rather than required, and that is forced: a
        # required attribute excluded from the mapping cannot reload its own
        # output -- measured, `from_json(to_json)` raises
        # `ValidationError: Missing required attribute: content`.
      end

      # Unwraps the stored BinaryContent. The `*args` form, because lutaml
      # defines this attribute's reader with `define_method` on this class and
      # the generated reader doubles as the builder-block setter, so overriding
      # it with a zero-arity reader would break `content "..."` in a builder
      # block.
      #
      # NOT because every attribute here takes that form. `lossiness`, declared
      # four lines above, is a zero-arity reader -- lutaml's enum path defines
      # it elsewhere. Measured: `instance_method(:lossiness).arity` is 0 against
      # -1 for `content`, and `conversion.lossiness("lossy")` raises
      # ArgumentError. Same shape as Inspection#meta (inspection.rb:160).
      def content(*args)
        unless args.empty?
          self.content = args.first
          return args.first
        end

        @content&.value
      end

      # A handler's own `Conversion` never knows its `output_path` -- it is
      # built before the write happens, and `Models::Base` seals (freezes)
      # every instance at construction, so the field cannot be set on this
      # object afterward. The caller (`Claricle.convert_one`) uses this once
      # the real destination is known, rather than re-listing every other
      # field by hand.
      def with_output_path(path)
        self.class.new(source_path: source_path, source_format: source_format,
                       target_format: target_format, lossiness: lossiness,
                       loss: loss, output_path: path, content: content)
      end

      private

      # `loss` is nil when no loss report exists (a Ruby handler, or a hub
      # body without one): "no information", which `lossiness` reports as
      # "unknown". Only a report becomes an Array, and `[]` means "nothing
      # was lost". Collapsing nil into [] would claim a faithful result.
      def validate_types
        super
        return if loss.nil? || Lutaml::Model::Utils.uninitialized?(loss)

        entries = []
        each_array(loss) do |entry|
          field = "loss[#{entries.size}]"
          refuse(field, "a loss entry", "nil") if entry.nil?
          entries << canonical_meta(unwrap_meta(entry), field)
        end
        @loss = entries unless object_frozen?(self)
      end

      # Runs BEFORE lutaml's own `validate!`, which is the whole point:
      # `validate!` reaches every attribute through `public_send`, so it calls
      # the `content` reader, and on a bad shape the reader is what dies.
      # `validate_types` is too late -- base.rb:288-292 orders `validate!`
      # ahead of it.
      #
      # Every non-String content refuses through `BinaryContent.cast`, EXCEPT
      # an Array: lutaml's collection path never calls `cast` on the Array
      # itself, so it is stored raw. Measured, `content: ["a"]` reached
      # `NoMethodError: undefined method 'value' for an instance of Array`
      # instead of refusing. `[1, 2]` DID refuse, but only because an Integer
      # ELEMENT tripped `cast` -- a guard that holds for the wrong reason, and
      # an Array of Strings walks straight past it.
      #
      # Reads the raw ivar, never the reader, for the same reason.
      def normalize
        raw = instance_variable_get(:@content)
        return if raw.nil? || raw.is_a?(BinaryContent)
        return if Lutaml::Model::Utils.uninitialized?(raw)

        refuse(:content, "a String", raw.class)
      end

      # `source_format`/`target_format`/`lossiness` are `required: true` on
      # the attribute itself, so lutaml's own `validate!` (runs before this,
      # per the comment on `normalize` above) already refuses a missing one,
      # wrapped in `Lutaml::Model::ValidationError` and naming the attribute.
      # Do not re-add a hand-rolled nil check here: see the gate record for
      # why `required: true` replaced one (the introspectable schema used to
      # disagree with the runtime refusal).
    end

    private_constant :BinaryContent
  end
end
