# frozen_string_literal: true

module Claricle
  module Emfsvg
    # SVG → EMF translation layer. Consumes Svg::* value objects,
    # produces an Eikogram::Emf::Model::Metafile via wire record construction.
    module Translation
      autoload :EmfRenderer, "claricle/emfsvg/translation/emf_renderer"
      autoload :HeaderBuilder, "claricle/emfsvg/translation/header_builder"
      autoload :RecordEmitter, "claricle/emfsvg/translation/record_emitter"
      autoload :Context, "claricle/emfsvg/translation/context"
      autoload :HandlerRegistry, "claricle/emfsvg/translation/handler_registry"
      autoload :Handlers, "claricle/emfsvg/translation/handlers"
      autoload :Scaler, "claricle/emfsvg/translation/scaler"
      autoload :DecimalDetector, "claricle/emfsvg/translation/decimal_detector"
      autoload :LocalOrigin, "claricle/emfsvg/translation/local_origin"
    end
  end
end
