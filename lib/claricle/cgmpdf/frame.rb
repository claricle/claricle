# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # The page box and the mapping from VDC onto it. The first corner of the
    # VDC extent lands on the lower-left corner of the page and the second
    # on the upper-right, so an extent whose y runs downwards is turned the
    # right way up (ISO/IEC 8632-1, the default device viewport).
    #
    # One VDC unit is one point in abstract scaling mode; in metric mode it
    # is the declared number of millimetres. A page larger than the largest
    # PDF page (14400 points, ISO 32000-1 Annex C) is scaled down to fit.
    class Frame
      POINTS_PER_MM = 72.0 / 25.4
      MAX_PAGE = 14_400.0
      # The page matrix keeps this many significant digits.
      SIGNIFICANT_DIGITS = 8
      # The extents ISO/IEC 8632-1 gives VDC when a picture declares none.
      DEFAULT_EXTENTS = {
        integer: [0, 0, 32_767, 32_767],
        real: [0, 0, 1, 1]
      }.freeze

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
        @width = Cgmpdf.number(extent_width * @scale)
        @height = Cgmpdf.number(extent_height * @scale)
      end

      def media_box = [0, 0, width, height]

      # The page matrix that takes VDC to points. Its scales come from the
      # page size as written, not from the unrounded scale, and keep eight
      # significant digits rather than four decimals: a small scale such as
      # 0.0028346 written as 0.0028 would draw the extent 1.2% short of its
      # page, and 0.0029 2.3% past it.
      def matrix
        sx = axis_scale(width, @x1, @x2)
        sy = axis_scale(height, @y1, @y2)
        [sx, 0, 0, sy, Cgmpdf.number(-@x1 * sx), Cgmpdf.number(-@y1 * sy)]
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
        sides = [extent_width, extent_height]
        raise Error, "the VDC extent of the picture is empty" if sides.min.zero?

        [scale, MAX_PAGE / sides.max].min
      end

      def extent_width = (@x2 - @x1).abs

      def extent_height = (@y2 - @y1).abs
    end
  end
end
