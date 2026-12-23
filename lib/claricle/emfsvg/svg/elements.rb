# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Svg
      # Subclasses of Svg::Element for the supported SVG shape vocabulary.
      # Each subclass parses its typed attributes at construction time
      # (no leptris node is retained). Register in Svg::Element's
      # registry so Svg::Element.from_node dispatches correctly.
      module Elements
        autoload :Stylable, "claricle/emfsvg/svg/elements/stylable"
        autoload :Rect, "claricle/emfsvg/svg/elements/rect"
        autoload :Circle, "claricle/emfsvg/svg/elements/circle"
        autoload :Ellipse, "claricle/emfsvg/svg/elements/ellipse"
        autoload :Line, "claricle/emfsvg/svg/elements/line"
        autoload :Polyline, "claricle/emfsvg/svg/elements/polyline"
        autoload :Polygon, "claricle/emfsvg/svg/elements/polygon"
        autoload :Path, "claricle/emfsvg/svg/elements/path"
        autoload :Group, "claricle/emfsvg/svg/elements/group"
        autoload :Defs, "claricle/emfsvg/svg/elements/defs"
        autoload :ClipPath, "claricle/emfsvg/svg/elements/clip_path"
        autoload :Text, "claricle/emfsvg/svg/elements/text"
        autoload :Image, "claricle/emfsvg/svg/elements/image"
        autoload :Pattern, "claricle/emfsvg/svg/elements/pattern"
      end
    end
  end
end

# Eager-load element subclasses so they register with Svg::Element at
# require time. The registry dispatch (Svg::Element.for) relies on all
# subclasses having called Element.register() by the time parsing starts.
require "claricle/emfsvg/svg/elements/stylable"
require "claricle/emfsvg/svg/elements/rect"
require "claricle/emfsvg/svg/elements/circle"
require "claricle/emfsvg/svg/elements/ellipse"
require "claricle/emfsvg/svg/elements/line"
require "claricle/emfsvg/svg/elements/polyline"
require "claricle/emfsvg/svg/elements/polygon"
require "claricle/emfsvg/svg/elements/path"
require "claricle/emfsvg/svg/elements/group"
require "claricle/emfsvg/svg/elements/defs"
require "claricle/emfsvg/svg/elements/clip_path"
require "claricle/emfsvg/svg/elements/text"
require "claricle/emfsvg/svg/elements/image"
require "claricle/emfsvg/svg/elements/pattern"

# Every element class has registered by now, so seal the table: from here it
# is GLOBAL READ-ONLY -- one deep-frozen table for every Ractor -- and a later
# `Element.register` lands in the calling Ractor's own registry.
Claricle::Emfsvg::Svg::Element.seal_registry
