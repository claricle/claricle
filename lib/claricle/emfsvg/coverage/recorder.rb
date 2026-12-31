# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Coverage
      # Counts, per EMF wire record class, how a conversion treated it: how
      # often it was seen, handled (a handler exists for it) or unhandled, and
      # which SVG elements were emitted while it was handled.
      #
      # The caller reports each record with {#record}, passing the builder
      # output appended while that record was handled.
      class Recorder
        # Opening tag names in a chunk of builder output. Closing tags (`</`)
        # and declarations (`<?`) do not match. CDATA sections and comments
        # match as a whole with no capture, so a `<` in text content
        # (ExtTextOutW writes its string as `<![CDATA[a<b]]>`) is not taken
        # for a tag.
        ELEMENT_PATTERN = /<!\[CDATA\[.*?(?:\]\]>|\z)|<!--.*?(?:-->|\z)|<([A-Za-z_][\w:.-]*)/m

        # Counts for one wire record class. `elements` maps an SVG element
        # name to how many times records of this class emitted it.
        Entry = Struct.new(:seen, :handled, :unhandled, :elements) do
          def initialize
            super(0, 0, 0, Hash.new(0))
          end
        end

        def initialize
          @entries = {}
        end

        # Count one record.
        #
        # @param wire_class [Class] the record's wire class
        # @param handled [Boolean] whether a handler exists for it
        # @param output [String] the SVG the builder appended for it
        # @return [self]
        def record(wire_class, handled:, output: "")
          entry = (@entries[wire_class] ||= Entry.new)
          entry.seen += 1
          if handled
            entry.handled += 1
          else
            entry.unhandled += 1
          end
          output.scan(ELEMENT_PATTERN) { |(name)| entry.elements[name] += 1 if name }
          self
        end

        # @return [Entry, nil] the counts for `wire_class`
        def [](wire_class)
          @entries[wire_class]
        end

        # @return [Array<Class>] every wire class seen, in first-seen order
        def wire_classes
          @entries.keys
        end

        # Plain-data view keyed by the short record name (e.g. "ExtTextOutW").
        #
        # @return [Hash{String => Hash}]
        def to_h
          @entries.to_h do |wire_class, entry|
            [short_name(wire_class),
             { seen: entry.seen, handled: entry.handled, unhandled: entry.unhandled,
               elements: entry.elements.to_a.to_h }]
          end
        end

        private

        def short_name(wire_class)
          wire_class.name.to_s.split("::").last || wire_class.to_s
        end
      end
    end
  end
end
