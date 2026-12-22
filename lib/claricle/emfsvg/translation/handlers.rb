# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Translation
      # Handlers are stateless callables that translate one Svg::Element
      # subclass into EMF records, operating on a Context. They are
      # registered in a HandlerRegistry, keyed by element class.
      module Handlers
        autoload :SharedGdi, "claricle/emfsvg/translation/handlers/shared_gdi"
        autoload :RectHandler, "claricle/emfsvg/translation/handlers/rect_handler"
        autoload :EllipseHandler, "claricle/emfsvg/translation/handlers/ellipse_handler"
        autoload :CircleHandler, "claricle/emfsvg/translation/handlers/circle_handler"
        autoload :LineHandler, "claricle/emfsvg/translation/handlers/line_handler"
        autoload :PolylineHandler, "claricle/emfsvg/translation/handlers/polyline_handler"
        autoload :PolygonHandler, "claricle/emfsvg/translation/handlers/polygon_handler"
        autoload :PathHandler, "claricle/emfsvg/translation/handlers/path_handler"
        autoload :MappedCircularArc, "claricle/emfsvg/translation/handlers/mapped_circular_arc"
        autoload :MappedArc, "claricle/emfsvg/translation/handlers/mapped_arc"
        autoload :MappedPie, "claricle/emfsvg/translation/handlers/mapped_pie"
        autoload :CircularArc, "claricle/emfsvg/translation/handlers/circular_arc"
        autoload :EllipticalArc, "claricle/emfsvg/translation/handlers/elliptical_arc"
        autoload :PathFlattener, "claricle/emfsvg/translation/handlers/path_flattener"
        autoload :GroupHandler, "claricle/emfsvg/translation/handlers/group_handler"
        autoload :TextHandler, "claricle/emfsvg/translation/handlers/text_handler"
        autoload :ImageHandler, "claricle/emfsvg/translation/handlers/image_handler"
        autoload :DefsHandler, "claricle/emfsvg/translation/handlers/defs_handler"
        autoload :ClipPathHandler, "claricle/emfsvg/translation/handlers/clip_path_handler"
      end
    end
  end
end
