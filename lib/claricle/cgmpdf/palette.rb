# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Turns a CGM colour into PDF RGB components between 0 and 1. A direct
    # colour is scaled by the COLOUR VALUE EXTENT; an indexed colour is looked
    # up in the colour table, which COLOUR TABLE elements fill in.
    #
    # The default table has the background colour, white, at index 0 and the
    # foreground colour, black, at index 1. An index nothing has defined is
    # drawn in the foreground colour.
    class Palette
      FOREGROUND = [0, 0, 0].freeze
      DEFAULT_TABLE = { 0 => [1, 1, 1].freeze, 1 => FOREGROUND }.freeze

      def initialize
        @table = DEFAULT_TABLE.dup
        @extent = nil
      end

      # COLOUR VALUE EXTENT: the direct colour values that mean none and full
      # intensity of each component.
      def extent!(minimum, maximum)
        @extent = [minimum, maximum]
      end

      # COLOUR TABLE: direct colours for consecutive indices from +start+.
      def define(start, colours, bits)
        colours.each_with_index { |colour, offset| @table[start + offset] = direct(colour, bits) }
      end

      # +colour+ is an eikogram-cgm Parameters::Colour; +bits+ is the direct
      # colour precision in force, which sets the default extent.
      def rgb(colour, bits)
        return direct(colour.value, bits) if colour.mode == :direct

        @table.fetch(colour.value, FOREGROUND)
      end

      def direct(components, bits)
        minimum, maximum = @extent || [[0] * 3, [(1 << bits) - 1] * 3]
        components.zip(minimum, maximum).map do |value, low, high|
          high == low ? 0 : Numbers.round(((value - low).to_f / (high - low)).clamp(0.0, 1.0))
        end
      end
    end
  end
end
