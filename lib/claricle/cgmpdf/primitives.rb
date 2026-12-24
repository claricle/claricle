# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Builds the outline of one GRAPHICAL PRIMITIVE element. #call answers
    # +[:line, path]+ for a primitive that is stroked, +[:area, path, edges]+
    # for a filled one (+edges+ being the visible part of its boundary, nil
    # for all of it), or nil when the element has nothing to draw, such as a
    # polyline of one point. The arc elements are built by {Arcs}.
    class Primitives
      # Element identifiers of class 4, and the method that builds each.
      BUILDERS = {
        1 => :polyline, 2 => :disjoint_polyline, 7 => :polygon, 8 => :polygon_set,
        11 => :rectangle, 12 => :circle, 17 => :ellipse
      }.freeze
      # EDGE OUT FLAG of POLYGON SET: 0 invisible, 1 visible, 2 close
      # invisible, 3 close visible.
      VISIBLE_FLAGS = [1, 3].freeze
      CLOSE_FLAGS = [2, 3].freeze

      def self.handles?(identifier) = BUILDERS.key?(identifier) || Arcs.handles?(identifier)

      def initialize(state)
        @state = state
      end

      def call(element)
        return Arcs.new(element, @state).call if Arcs.handles?(element.identifier)

        @element = element
        send(BUILDERS.fetch(element.identifier))
      end

      private

      def polyline
        points = typed_points
        [:line, Path.new.polyline(points)] if points.size > 1
      end

      def disjoint_polyline
        raw = reader
        points = raw.finish(raw.all { raw.point })
        path = Path.new
        points.each_slice(2) { |from, to| path.move(from).line(to) if to }
        [:line, path] unless path.empty?
      end

      def polygon
        points = typed_points
        [:area, Path.new.polyline(points, close: true)] if points.size > 1
      end

      def polygon_set
        raw = reader
        entries = raw.finish(raw.all { [raw.point, raw.enum] })
        fill = Path.new
        edges = Path.new
        entries.slice_after { |(_point, flag)| CLOSE_FLAGS.include?(flag) }
               .each { |subpath| polygon_subpath(subpath, fill, edges) }
        [:area, fill, edges]
      end

      def polygon_subpath(subpath, fill, edges)
        points = subpath.map(&:first)
        fill.polyline(points, close: true)
        subpath.each_with_index do |(point, flag), index|
          edges.move(point).line(points[(index + 1) % points.size]) if VISIBLE_FLAGS.include?(flag)
        end
      end

      def rectangle
        extent = @element.parameters
        x1, y1 = xy(extent.first_corner)
        x2, y2 = xy(extent.second_corner)
        [:area, Path.new.polyline([[x1, y1], [x2, y1], [x2, y2], [x1, y2]], close: true)]
      end

      def circle
        circle = @element.parameters
        full(Geometry::Oval.circle(xy(circle.centre), circle.radius.to_f))
      end

      def ellipse
        ellipse = @element.parameters
        centre = xy(ellipse.centre)
        u, v = ellipse.conjugate_diameter_endpoints.map do |point|
          x, y = xy(point)
          [x - centre[0], y - centre[1]]
        end
        full(Geometry::Oval.new(centre: centre, u: u, v: v))
      end

      def full(oval) = [:area, Path.new.arc(oval, 0, Geometry::FULL).close]

      def typed_points = @element.parameters.points.map { |point| xy(point) }

      def reader = RawReader.new(@element.octets, @state)

      def xy(point) = [point.x.to_f, point.y.to_f]
    end
  end
end
