# frozen_string_literal: true

module Claricle
  module Postsvg
    module Svg
      # Element subclass catalogue. Each subclass is registered with its
      # SVG tag name, and svg.rb loads every one of them at require time --
      # the registry a Ractor dispatches through has to be seeded from a
      # table that is already complete (see Svg::Element). +load_all+ keeps
      # its name: the autoloads it used to force have all fired by then.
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

# Load every element class so each registers, then seal the table: from here
# it is GLOBAL READ-ONLY -- one deep-frozen table for every Ractor -- and a
# later `Element.register` lands in the calling Ractor's own registry.
# Leaving these to `Svg::Parser` meant `Element::REGISTRY` filled at runtime,
# which no worker Ractor can do.
require "claricle/postsvg/svg/elements/svg"
require "claricle/postsvg/svg/elements/group"
require "claricle/postsvg/svg/elements/path"
require "claricle/postsvg/svg/elements/rect"
require "claricle/postsvg/svg/elements/circle"
require "claricle/postsvg/svg/elements/ellipse"
require "claricle/postsvg/svg/elements/line"
require "claricle/postsvg/svg/elements/polyline"
require "claricle/postsvg/svg/elements/polygon"
require "claricle/postsvg/svg/elements/text"
require "claricle/postsvg/svg/elements/image"
require "claricle/postsvg/svg/elements/defs"
require "claricle/postsvg/svg/elements/clip_path"
Claricle::Postsvg::Svg::Element.seal_registry
