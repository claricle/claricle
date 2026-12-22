# frozen_string_literal: true

module Claricle
  module Postsvg
    module Svg
      # Element subclass catalogue. Each subclass is registered with its
      # SVG tag name. The +load_all!+ class method forces each autoload
      # to fire; this populates the Element.registry so Svg::Parser can
      # dispatch by tag name.
      module Elements
        autoload :Svg, "claricle/postsvg/svg/elements/svg"
        autoload :Group, "claricle/postsvg/svg/elements/group"
        autoload :Path, "claricle/postsvg/svg/elements/path"
        autoload :Rect, "claricle/postsvg/svg/elements/rect"
        autoload :Circle, "claricle/postsvg/svg/elements/circle"
        autoload :Ellipse, "claricle/postsvg/svg/elements/ellipse"
        autoload :Line, "claricle/postsvg/svg/elements/line"
        autoload :Polyline, "claricle/postsvg/svg/elements/polyline"
        autoload :Polygon, "claricle/postsvg/svg/elements/polygon"
        autoload :Text, "claricle/postsvg/svg/elements/text"
        autoload :Image, "claricle/postsvg/svg/elements/image"
        autoload :Defs, "claricle/postsvg/svg/elements/defs"
        autoload :ClipPath, "claricle/postsvg/svg/elements/clip_path"

        class << self
          def load_all!
            constants.each { |c| const_get(c) }
          end
        end
      end
    end
  end
end
