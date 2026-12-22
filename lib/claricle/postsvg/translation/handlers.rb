# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      # SVG element handler catalogue. One handler class per supported
      # SVG element. Each implements +.call(element, context)+.
      module Handlers
        autoload :SvgHandler, "claricle/postsvg/translation/handlers/svg_handler"
        autoload :GroupHandler, "claricle/postsvg/translation/handlers/group_handler"
        autoload :PathHandler, "claricle/postsvg/translation/handlers/path_handler"
        autoload :RectHandler, "claricle/postsvg/translation/handlers/rect_handler"
        autoload :CircleHandler, "claricle/postsvg/translation/handlers/circle_handler"
        autoload :EllipseHandler, "claricle/postsvg/translation/handlers/ellipse_handler"
        autoload :LineHandler, "claricle/postsvg/translation/handlers/line_handler"
        autoload :PolylineHandler, "claricle/postsvg/translation/handlers/polyline_handler"
        autoload :PolygonHandler, "claricle/postsvg/translation/handlers/polygon_handler"
        autoload :TextHandler, "claricle/postsvg/translation/handlers/text_handler"
        autoload :ImageHandler, "claricle/postsvg/translation/handlers/image_handler"
        autoload :DefsHandler, "claricle/postsvg/translation/handlers/defs_handler"
        autoload :ClipPathHandler,
                 "claricle/postsvg/translation/handlers/clip_path_handler"
        autoload :OpenHandler, "claricle/postsvg/translation/handlers/open_handler"
        autoload :Shared, "claricle/postsvg/translation/handlers/shared"
      end
    end
  end
end
