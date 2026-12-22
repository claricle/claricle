# frozen_string_literal: true

require_relative "view_box"

module Claricle
  module PostscriptFidelity
    # Restates the page box and the flip postsvg wrote in viewport
    # coordinates: the BoundingBox line, the flip height and the fit mapping.
    module Orientation
      module_function

      # [BoundingBox line, flip height, [scale, dx, dy]] for the page postsvg wrote.
      def mapping(svg, box)
        fit = ViewBox.fit(svg)
        if fit
          width, height, scale, dx, dy = fit
          ["%%BoundingBox: 0 0 #{number(width)} #{number(height)}", height, [scale, dx, dy]]
        else
          height = ViewBox.viewport_sum(svg) || (box[1] + box[3])
          [reflect_box(box, height), height, [1.0, 0.0, 0.0]]
        end
      end

      # The page box in PostScript's y-up page coordinates.
      def reflect_box(box, sum)
        llx, lly, urx, ury = box
        bbox = [llx, sum - ury, urx, sum - lly].map { |value| number(value) }.join(" ")
        "%%BoundingBox: #{bbox}"
      end

      # postsvg has already flipped about `flipped = box[3] - box[1]`; this
      # prefix restates the mapping against the viewport height `height`,
      # applies the xMidYMid meet fit and removes a rebased viewBox origin.
      def prefix(box, height, motion, origin)
        scale, dx, dy = motion
        ox, oy = origin
        flipped = box[3] - box[1]
        translate_prefix(dx - (scale * ox), height - (scale * flipped) + (scale * oy) - dy) +
          scale_prefix(scale)
      end

      def translate_prefix(shift_x, shift_y)
        return "" if shift_x.zero? && shift_y.zero?

        "#{number(shift_x)} #{number(shift_y)} translate\n"
      end

      def scale_prefix(scale)
        return "" if scale == 1

        "#{number(scale)} #{number(scale)} scale\n"
      end

      def number(value)
        text = format("%.12f", value).sub(/\.?0+\z/, "")
        text == "-0" ? "0" : text
      end

      private_class_method :reflect_box, :translate_prefix, :scale_prefix
    end
  end
end
