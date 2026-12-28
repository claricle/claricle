# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # The metafile descriptor elements (class 1), by the identifiers of
    # ISO/IEC 8632-3: 8 COLOUR INDEX PRECISION, 9 MAXIMUM COLOUR INDEX,
    # 10 COLOUR VALUE EXTENT, 11 METAFILE ELEMENT LIST, 12 METAFILE DEFAULTS
    # REPLACEMENT, 13 FONT LIST and on. eikogram-cgm 0.1.1 leaves COLOUR INDEX
    # PRECISION out and numbers every later element one or more too low, so
    # the identifiers and the names reported here are the standard's, not
    # the gem's.
    #
    # Read COLOUR INDEX PRECISION, COLOUR VALUE EXTENT and FONT LIST here. The parser
    # already carries the other precisions in its state.
    class MetafileDescriptor
      COLOUR_INDEX_PRECISION = 8
      COLOUR_VALUE_EXTENT = 10
      FONT_LIST = 13
      PASSIVE = [*1..7, 9, 11, *14..18].freeze
      NAMES = {
        COLOUR_INDEX_PRECISION => "COLOUR INDEX PRECISION", FONT_LIST => "FONT LIST",
        COLOUR_VALUE_EXTENT => "COLOUR VALUE EXTENT", 12 => "METAFILE DEFAULTS REPLACEMENT",
        19 => "COLOUR MODEL", 20 => "COLOUR CALIBRATION", 21 => "FONT PROPERTIES",
        22 => "GLYPH MAPPING", 23 => "SYMBOL LIBRARY LIST", 24 => "PICTURE DIRECTORY"
      }.freeze

      attr_reader :fonts

      def initialize(state:, palette:, warnings:)
        @fonts = []
        @state = state
        @palette = palette
        @warnings = warnings
      end

      def element(element)
        reader = RawReader.new(element.octets, @state)
        case element.identifier
        when COLOUR_INDEX_PRECISION then @state.colour_index_bits = reader.precision
        when COLOUR_VALUE_EXTENT then @palette.extent!(*reader.colour_extent)
        when FONT_LIST then @fonts = reader.font_list
        else
          report(element, :unsupported_element, "it is not applied") unless PASSIVE.include?(element.identifier)
        end
      rescue RawReader::Short
        report(element, :undecodable_element, "its parameters do not match its data types")
      end

      private

      def report(element, code, reason)
        name = NAMES.fetch(element.identifier) { "METAFILE DESCRIPTOR #{element.identifier}" }
        @warnings << Warning.new(code: code, element: name, offset: element.offset,
                                 message: "#{name} at octet #{element.offset}: #{reason}")
      end
    end
  end
end
