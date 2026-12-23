# frozen_string_literal: true

module Claricle
  module Postsvg
    # SVG domain model. Built once from a leptris-parsed document;
    # consumed by the Translation layer (SVG -> PS).
    #
    # Svg::* value objects know nothing about PostScript. Their job is
    # to present SVG semantics in a typed, immutable form.
    module Svg
      autoload :Element, "claricle/postsvg/svg/element"
      autoload :OpenElement, "claricle/postsvg/svg/element"
      autoload :Document, "claricle/postsvg/svg/document"
      autoload :Parser, "claricle/postsvg/svg/parser"
      autoload :AttributeParser, "claricle/postsvg/svg/attribute_parser"
      autoload :Paint, "claricle/postsvg/svg/paint"
      autoload :Stroke, "claricle/postsvg/svg/stroke"
      autoload :TransformList, "claricle/postsvg/svg/transform_list"
      autoload :PathData, "claricle/postsvg/svg/path_data"
      autoload :ClipPathRegistry, "claricle/postsvg/svg/clip_path_registry"
      autoload :Elements, "claricle/postsvg/svg/elements"
    end
  end
end

# Loading the element catalogue here, rather than when the parser first
# runs, is what lets Svg::Element seal its registry at require time.
require "claricle/postsvg/svg/elements"
