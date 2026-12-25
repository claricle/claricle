# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # The line, edge, text and fill attributes in force, as the eikogram-cgm
    # parameters that set them. Every picture starts from the defaults of
    # ISO/IEC 8632-1: width 1 in scaled mode, colour index 1, a hollow
    # interior and invisible edges.
    class Attributes
      TEXT_ALIGNMENT = 18
      # LINE COLOUR, TEXT COLOUR, FILL COLOUR and EDGE COLOUR.
      COLOURS = [4, 14, 23, 29].freeze
      # ATTRIBUTE elements this class applies, keyed by element identifier.
      SETTERS = {
        3 => :line_width=, 4 => :line_colour=, 10 => :font_index=,
        14 => :text_colour=, 15 => :character_height=, 22 => :interior_style=,
        23 => :fill_colour=, 28 => :edge_width=, 29 => :edge_colour=,
        30 => :edge_visibility=
      }.freeze
      # LINE WIDTH and EDGE WIDTH.
      WIDTHS = [3, 28].freeze

      attr_accessor :line_width, :line_colour, :fill_colour, :edge_width, :edge_colour, :text_colour
      attr_reader :interior_style, :font_index, :character_height, :alignment

      def initialize
        default_size = ::Eikogram::Cgm::Parameters::Size.new(value: 1, mode: :scaled)
        default_colour = ::Eikogram::Cgm::Parameters::Colour.new(mode: :indexed, value: 1)
        @line_width = @edge_width = default_size
        @line_colour = @fill_colour = @edge_colour = @text_colour = default_colour
        @font_index = 1
        @alignment = [0, 0, 0, 0]
        @interior_style = :hollow
        @edge_visible = false
      end

      def self.handles?(identifier) = SETTERS.key?(identifier)

      def self.raw?(identifier) = identifier == TEXT_ALIGNMENT || COLOURS.include?(identifier)

      def decode(identifier, reader)
        return @alignment = reader.alignment if identifier == TEXT_ALIGNMENT

        apply(identifier, reader.colour)
      end

      # Sets the attribute. Returns why the value had to be corrected, or nil:
      # a line or edge width below zero is drawn as zero, since a PDF line
      # width cannot be negative (ISO 32000-1, 8.4.3.2).
      def apply(identifier, parameters)
        if WIDTHS.include?(identifier) && parameters.value.negative?
          public_send(SETTERS.fetch(identifier), parameters.with(value: 0))
          return "a negative width of #{Numbers.round(parameters.value)} is drawn as zero"
        end

        public_send(SETTERS.fetch(identifier), parameters)
        nil
      end

      def interior_style=(parameters)
        @interior_style = parameters.meaning
      end

      def font_index=(parameters)
        @font_index = parameters.value
      end

      def character_height=(parameters)
        @character_height = parameters.value.to_f.abs
      end

      def edge_visibility=(parameters)
        @edge_visible = parameters.meaning == :on
      end

      def edge_visible? = @edge_visible
    end
  end
end
