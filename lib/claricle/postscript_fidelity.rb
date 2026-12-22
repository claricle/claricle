# frozen_string_literal: true

require "rexml/document"
require_relative "detector"
require_relative "postscript_fidelity/view_box"
require_relative "postscript_fidelity/orientation"
require_relative "postscript_fidelity/verdict"

module Claricle
  # Closes the silent losses in the SVG -> PS/EPS writer that postsvg 0.3.1
  # does not, so the `:lossless` verdict for the shapes Lossiness proves
  # kept is true. `repair` rewrites the SVG before the writer sees it;
  # `orient` fixes the PostScript it returns. Both pass their input
  # through untouched when they cannot read it, leaving the writer's own
  # error to surface.
  #
  # postsvg 0.3.1 fixes the y-down flip, rgb() paint, unstroked lines and
  # upright text itself. What still needs correcting here:
  #
  #   attribute_parser.rb  number() takes bare "-?\d+(\.\d+)?" only: "10px", ".5", "+5" read as 0
  #   line_handler.rb      a <line> is emitted stroked even when its paint is none
  #   svg/parser.rb        viewBox is read as [llx lly urx ury], so a non-zero origin is
  #                        misplaced: `repair` rewrites it to origin 0 0, `orient` shifts by it.
  #   ps_renderer.rb       width/height are ignored when a viewBox is present: `orient` fits the
  #                        viewBox into them (xMidYMid meet) and sizes the page to them.
  #   ps_renderer.rb       the page flip uses the content-expanded box height, not the SVG
  #                        viewport's; `orient` restates the flip and the BoundingBox in the
  #                        viewport's own coordinates.
  module PostscriptFidelity
    SVG_NAMESPACE = "http://www.w3.org/2000/svg"
    LENGTH_ATTRIBUTES = %w[width height x y x1 y1 x2 y2].freeze
    PAINT_ATTRIBUTES = %w[fill stroke].freeze
    LENGTH = /\A[ \t\r\n]*([+-]?(?:\d+\.\d+|\.\d+|\d+))(?:px)?[ \t\r\n]*\z/i
    RGB = /\A[ \t\r\n]*rgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)[ \t\r\n]*\z/
    STROKE_INHERITING = %w[stroke style class].freeze
    BBOX = /^%%BoundingBox: (\S+) (\S+) (\S+) (\S+)$/
    HINT = /px|rgb\(|<line|[+.]\d|viewBox/i

    POSTSCRIPT_TARGETS = %i[eps ps].freeze

    module_function

    # Yields the SVG to hand the delegate and returns what it produced,
    # corrected. Other targets pass straight through.
    def convert(svg, target)
      return yield(svg) unless POSTSCRIPT_TARGETS.include?(target)

      fixed = repair(svg)
      orient(yield(fixed), fixed, ViewBox.rebased_origin(svg, fixed))
    end

    def repair(svg)
      return svg unless svg.match?(HINT)

      doc = REXML::Document.new(svg)
      return svg unless doc.root && doc.encoding == "UTF-8"

      changed = svg_elements(doc.root).map { |element| repaired?(element, doc) }
      changed << ViewBox.rebase_origin?(doc.root)
      changed.any? ? doc.to_s : svg
    rescue REXML::ParseException, RuntimeError, EncodingError, ArgumentError
      svg
    end

    # postsvg's own coordinate conversion flips about `box[3] - box[1]` (the
    # content-expanded box height); the flip belongs to the SVG viewport.
    # Restate both the flip and the page box in viewport coordinates.
    def orient(postscript, svg, origin = [0.0, 0.0])
      match = BBOX.match(postscript)
      return postscript unless match && postscript.include?("%%EndComments\n")

      box = match.captures.map { |text| Float(text, exception: false) }
      return postscript unless box.all?

      rewritten, height, motion = Orientation.mapping(svg, box)
      prefix = Orientation.prefix(box, height, motion, origin)

      postscript.sub(BBOX) { rewritten }
                .sub("%%EndComments\n") { "%%EndComments\n#{prefix}" }
    end

    def svg_elements(root)
      found = [root]
      root.each_recursive { |el| found << el }
      found.select { |el| el.namespace == SVG_NAMESPACE }
    end

    def repaired?(element, doc)
      return removed_unstroked_line?(element, doc) if element.name == "line"

      edits = element.attributes.map { |name, value| [name, rewrite(name, value)] }
      edits.reject! { |name, value| value.nil? || element.attributes[name] == value }
      edits.each { |name, value| element.attributes[name] = value }
      edits.any?
    end

    def rewrite(name, value)
      if LENGTH_ATTRIBUTES.include?(name) && (match = LENGTH.match(value))
        Orientation.number(Float(match[1]))
      elsif PAINT_ATTRIBUTES.include?(name) && (match = RGB.match(value))
        match.captures.map { |channel| format("%02x", [channel.to_i, 255].min) }.join.prepend("#")
      end
    end

    # Only a line whose stroke is certainly none: its own `stroke` says so, or
    # nothing from it, its ancestors or a stylesheet can supply one.
    def removed_unstroked_line?(line, doc)
      return false if line.attributes["style"] || line.attributes["class"]
      return false unless line.attributes["stroke"] == "none" || stroke_free?(line, doc)

      line.remove
      true
    end

    def stroke_free?(line, doc)
      return false if line.attributes["stroke"] || svg_elements(doc.root).any? { |el| el.name == "style" }

      ancestors = []
      node = line.parent
      while node.is_a?(REXML::Element)
        ancestors << node
        node = node.parent
      end
      ancestors.none? { |el| STROKE_INHERITING.any? { |name| el.attributes[name] } }
    end

    private_class_method :svg_elements, :repaired?, :rewrite, :removed_unstroked_line?, :stroke_free?
  end

  private_constant :PostscriptFidelity
end
