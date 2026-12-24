# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Builds the outline of one arc element, in the shape {Primitives}
    # answers. eikogram-cgm keeps these as raw octets, so each is read with
    # a {RawReader}.
    #
    # Centre and elliptical arcs run counterclockwise from the start vector
    # to the end vector (for the ellipse, from the first conjugate diameter
    # towards the second). CENTRE REVERSED runs clockwise instead. A
    # three-point arc runs from the first point through the second to the
    # third; three points on one line make a straight line, or nothing for
    # the closed form.
    class Arcs
      CENTRE_REVERSED = 20
      BUILDERS = {
        13 => :three_point, 14 => :three_point_close, 15 => :centre, 16 => :centre_close,
        18 => :elliptical, 19 => :elliptical_close, CENTRE_REVERSED => :centre
      }.freeze
      # CLOSE TYPE of the closed arcs: 0 closes through the centre (pie),
      # 1 closes with a straight chord.
      PIE = 0

      def self.handles?(identifier) = BUILDERS.key?(identifier)

      def initialize(element, state)
        @element = element
        @raw = RawReader.new(element.octets, state)
      end

      def call = send(BUILDERS.fetch(@element.identifier))

      private

      def three_point
        points = @raw.finish([@raw.point, @raw.point, @raw.point])
        oval = Geometry.circumcircle(points)
        return [:line, Path.new.polyline([points.first, points.last])] unless oval

        [:line, Path.new.arc(oval, *Geometry.three_point_angles(oval.centre, points))]
      end

      def three_point_close
        points = [@raw.point, @raw.point, @raw.point]
        close_type = @raw.finish(@raw.enum)
        oval = Geometry.circumcircle(points)
        closed(oval, Geometry.three_point_angles(oval.centre, points), close_type) if oval
      end

      def centre
        oval, angles = centre_arc
        @raw.finish(nil)
        [:line, Path.new.arc(oval, *angles)]
      end

      def centre_close
        oval, angles = centre_arc
        closed(oval, angles, @raw.finish(@raw.enum))
      end

      # Centre, start vector, end vector, radius.
      def centre_arc
        centre = @raw.point
        from, to = [@raw.vector, @raw.vector].map { |vector| Math.atan2(vector[1], vector[0]) }
        # Reflect both angles to use the same wrap and full-turn rules.
        finish = if @element.identifier == CENTRE_REVERSED
                   -Geometry.counterclockwise(-from, -to)
                 else
                   Geometry.counterclockwise(from, to)
                 end
        [Geometry::Oval.circle(centre, @raw.vdc), [from, finish]]
      end

      def elliptical
        oval, angles = elliptical_arc
        @raw.finish(nil)
        [:line, Path.new.arc(oval, *angles)] if angles
      end

      def elliptical_close
        oval, angles = elliptical_arc
        close_type = @raw.finish(@raw.enum)
        closed(oval, angles, close_type) if angles
      end

      # Centre, the two conjugate diameter endpoints, start vector, end
      # vector. The angles are nil when the conjugate diameters are
      # parallel.
      def elliptical_arc
        centre = @raw.point
        u, v = [@raw.point, @raw.point].map { |point| Geometry.difference(point, centre) }
        oval = Geometry::Oval.new(centre: centre, u: u, v: v)
        from, to = [@raw.vector, @raw.vector].map { |vector| oval.parameter(vector) }
        [oval, from && to && [from, Geometry.counterclockwise(from, to)]]
      end

      def closed(oval, angles, close_type)
        path = Path.new.arc(oval, *angles)
        path.line(oval.centre) if close_type == PIE
        [:area, path.close]
      end
    end
  end
end
