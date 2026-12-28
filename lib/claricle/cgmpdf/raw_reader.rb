# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Reads raw parameter lists for geometry and colour, including colours
    # that depend on the metafile's COLOUR INDEX PRECISION.
    # The gem's cursor and decoder read each value with the widths in
    # force at that element.
    #
    # Every read either returns a value or raises {Short}, which the
    # interpreter turns into an +:undecodable_element+ warning.
    class RawReader
      # An enumerated value is a 16-bit signed integer in the binary
      # encoding, whatever the integer precision (ISO/IEC 8632-3, 6.3).
      ENUM_BITS = 16
      DIRECT_COMPONENTS = 3

      class Short < StandardError; end

      def initialize(octets, state)
        @cursor = ::Eikogram::Cgm::Binary::Cursor.new(octets)
        @state = state
      end

      def empty? = @cursor.empty?

      def point
        value = present(decoder.point_value(@cursor, @state))
        [value.x.to_f, value.y.to_f]
      end

      def vdc = present(decoder.vdc_value(@cursor, @state)).to_f

      def vector = [vdc, vdc]

      def enum = present(@cursor.read_signed(ENUM_BITS))

      def font_list = all { present(@cursor.read_string) }

      def alignment
        horizontal = enum
        vertical = enum
        finish([horizontal, vertical, real, real])
      end

      def precision = finish(present(decoder.precision_value(@cursor, @state))).bits

      def colour = finish(present(decoder.colour_value(@cursor, @state)))

      # BACKGROUND COLOUR is always direct, even in indexed mode.
      def background_colour = finish(direct_colour)

      def colour_index = present(@cursor.read_unsigned(@state.colour_index_bits))

      def direct_colour
        Array.new(DIRECT_COMPONENTS) { present(@cursor.read_unsigned(@state.colour_bits)) }
      end

      # COLOUR TABLE: the starting index and the direct colours after it.
      def colour_table
        start = colour_index
        [start, finish(all { direct_colour })]
      end

      # COLOUR VALUE EXTENT: the minimum and maximum direct colour.
      def colour_extent
        minimum = direct_colour
        [minimum, finish(direct_colour)]
      end

      # Reads the block's item until the list ends; an empty list is short.
      def all
        items = []
        items << yield until empty?
        present(items.empty? ? nil : items)
      end

      # The last read must have used every octet, as the gem requires of the
      # elements it decodes itself.
      def finish(value)
        raise Short unless empty?

        value
      end

      private

      def real = present(@cursor.read_real(@state.real_precision)).to_f

      def decoder = ::Eikogram::Cgm::Binary::Decoder

      def present(value)
        raise Short if value.nil?

        value
      end
    end
  end
end
