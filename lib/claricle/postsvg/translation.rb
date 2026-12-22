# frozen_string_literal: true

module Claricle
  module Postsvg
    # SVG → PS translation layer. Consumes Svg::* value objects and
    # produces a Model::Program whose records a Serializer can write to
    # PS source. The model is the single source of truth: handlers
    # build records; the serializer consumes them later.
    module Translation
      autoload :PsRenderer, "claricle/postsvg/translation/ps_renderer"
      autoload :HandlerRegistry, "claricle/postsvg/translation/handler_registry"
      autoload :Context, "claricle/postsvg/translation/context"
      autoload :RecordEmitter, "claricle/postsvg/translation/record_emitter"
      autoload :Handlers, "claricle/postsvg/translation/handlers"
      autoload :BoundingBox, "claricle/postsvg/translation/bounding_box"
      autoload :ArcConverter, "claricle/postsvg/translation/arc_converter"
    end
  end
end
