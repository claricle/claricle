# frozen_string_literal: true

module Claricle
  module Emfsvg
    # Pure SVG domain model. No EMF knowledge lives here.
    #
    # Svg::Parser consumes a leptris-parsed SVG document and produces
    # Svg::Document / Svg::Element value objects. Translation layer
    # (Claricle::Emfsvg::Translation) consumes these.
    module Svg
      autoload :Document, "claricle/emfsvg/svg/document"
      autoload :Element, "claricle/emfsvg/svg/element"
      autoload :OpenElement, "claricle/emfsvg/svg/element"
      autoload :Parser, "claricle/emfsvg/svg/parser"
      autoload :AttributeParser, "claricle/emfsvg/svg/attribute_parser"
      autoload :Color, "claricle/emfsvg/svg/color"
      autoload :Paint, "claricle/emfsvg/svg/paint"
      autoload :Stroke, "claricle/emfsvg/svg/stroke"
      autoload :PathData, "claricle/emfsvg/svg/path_data"
      autoload :TransformParser, "claricle/emfsvg/svg/transform_parser"
      autoload :ClipPathRegistry, "claricle/emfsvg/svg/clip_path_registry"
      autoload :Elements, "claricle/emfsvg/svg/elements"
    end
  end
end

require "claricle/emfsvg/svg/elements"
