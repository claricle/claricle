# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # The page box and the mapping from VDC onto it. The first corner of the
    # VDC extent lands on the lower-left corner of the page and the second
    # on the upper-right, so an extent whose y runs downwards is turned the
    # right way up (ISO/IEC 8632-1, the default device viewport).
    #
    # One VDC unit is one point in abstract scaling mode; in metric mode it
    # is the declared number of millimetres. Scale both axes together to
    # keep each side within the PDF page limits (ISO 32000-1 Annex C).
    class Frame
      POINTS_PER_MM = 72.0 / 25.4
      MIN_PAGE = 3.0
      MAX_PAGE = 14_400.0
      # At eight significant digits large scales are emitted as integers.
      # Keep them within the PDF signed integer range (ISO 32000-1, Annex C).
      MAX_MATRIX_SCALE = (2**31) - 1
      # The page matrix keeps this many significant digits.
      SIGNIFICANT_DIGITS = 8
      # The extents ISO/IEC 8632-1 gives VDC when a picture declares none.
      DEFAULT_EXTENTS = Ractor.make_shareable(
        { integer: [0, 0, 32_767, 32_767], real: [0, 0, 1, 1] }
      )

      attr_reader :width, :height

      def self.for(extent, vdc_type:, metric_factor: nil)
        corners = extent ? corner_values(extent) : DEFAULT_EXTENTS.fetch(vdc_type)
        scale = metric_factor ? metric_factor.to_f * POINTS_PER_MM : 1.0
        new(corners, scale)
      end

      def self.corner_values(extent)
        [extent.first_corner, extent.second_corner].flat_map { |point| [point.x.to_f, point.y.to_f] }
      end
      private_class_method :corner_values

      def initialize(corners, scale)
        @x1, @y1, @x2, @y2 = corners
        @scale = fit(scale)
        @vdc_precision = 4 + [Math.log10(@scale).ceil, 0].max
        raise Error, "the VDC extent vanishes at PDF coordinate precision" if collapsed?

        @width = Numbers.round(extent_width * @scale)
        @height = Numbers.round(extent_height * @scale)
      end

      def media_box = [0, 0, width, height]

      # The page matrix magnifies rounding errors too. Keep an extra decimal
      # per power of ten of enlargement for both paths and stroke widths.
      def vdc_number(value) = value.round(@vdc_precision)

      # The page matrix that takes VDC to points. Its scales come from the
      # page size as written, not from the unrounded scale, and keep eight
      # significant digits rather than four decimals: a small scale such as
      # 0.0028346 written as 0.0028 would draw the extent 1.2% short of its
      # page, and 0.0029 2.3% past it.
      def matrix
        sx = axis_scale(width, @x1, @x2)
        sy = axis_scale(height, @y1, @y2)
        [sx, 0, 0, sy, Numbers.round(-@x1 * sx), Numbers.round(-@y1 * sy)]
      end

      # Cancel only the page reflections at the text anchor, keeping the
      # page scale for both the glyphs and their alignment offsets.
      def text_matrix(point)
        return if @x2 > @x1 && @y2 > @y1

        [@x2 <=> @x1, 0, 0, @y2 <=> @y1, vdc_number(point.x), vdc_number(point.y)]
      end

      # A line or edge width in VDC units. A scaled width is a multiple of a
      # nominal one-point line; a fractional one is a fraction of the VDC
      # extent's width.
      def width_in_vdc(size)
        value = size.value.to_f
        case size.mode
        when :absolute then value
        when :fractional then value * extent_width
        when :millimetre then value * POINTS_PER_MM / @scale
        else value / @scale
        end
      end

      # The nominal one-point line, in VDC units.
      def nominal_width = 1.0 / @scale

      def default_character_height = [extent_width, extent_height].max / 100.0

      private

      # Points per VDC unit along one axis, signed by the axis direction.
      def axis_scale(size, from, to)
        significant(size.fdiv((to - from).abs) * (to <=> from))
      end

      def significant(value)
        return 0 if value.zero?

        rounded = value.round(SIGNIFICANT_DIGITS - 1 - Math.log10(value.abs).floor)
        rounded == rounded.to_i ? rounded.to_i : rounded
      end

      def fit(scale)
        short, long = [extent_width, extent_height].minmax
        raise Error, "the VDC extent of the picture is empty" if short.zero?

        minimum = MIN_PAGE / short
        maximum = [MAX_PAGE / long, MAX_MATRIX_SCALE].min
        raise Error, "the VDC extent cannot fit the PDF page limits" if minimum > maximum

        scale.clamp(minimum, maximum)
      end

      # Compare the corners at the same precision used for the path.
      def collapsed?
        vdc_number(@x1) == vdc_number(@x2) || vdc_number(@y1) == vdc_number(@y2)
      end

      def extent_width = (@x2 - @x1).abs

      def extent_height = (@y2 - @y1).abs
    end
  end
end
