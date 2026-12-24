# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # The arithmetic behind the curved primitives. A circle, an ellipse and
    # every arc are one shape, an {Oval}, drawn as cubic Bézier segments of at
    # most a quarter turn each.
    module Geometry
      QUARTER = Math::PI / 2
      FULL = 2 * Math::PI

      # The image of the unit circle under +centre + u*cos(t) + v*sin(t)+:
      # +u+ and +v+ are conjugate radii (for a circle, the radius along x and
      # along y), so one formula covers circles, ellipses and their arcs.
      Oval = Data.define(:centre, :u, :v) do
        def self.circle(centre, radius) = new(centre: centre, u: [radius, 0], v: [0, radius])

        def point_at(angle) = Geometry.combine(centre, u, v, Math.cos(angle), Math.sin(angle))

        def tangent_at(angle) = Geometry.combine([0, 0], v, u, Math.cos(angle), -Math.sin(angle))

        # The Bézier segments from +from+ to +to+ (radians, either
        # direction), each as [control1, control2, end].
        def bezier_arc(from, to)
          count = [((to - from).abs / QUARTER).ceil, 1].max
          step = (to - from) / count
          handle = 4.0 / 3 * Math.tan(step / 4)
          Array.new(count) { |index| segment(from + (index * step), step, handle) }
        end

        # The angle of +vector+ in the frame of the conjugate radii, or nil
        # when they do not span the plane.
        def parameter(vector)
          determinant = Geometry.cross(u, v)
          return nil if determinant.zero?

          Math.atan2(Geometry.cross(u, vector) / determinant, Geometry.cross(vector, v) / determinant)
        end

        private

        def segment(start, step, handle)
          finish = start + step
          [Geometry.offset(point_at(start), tangent_at(start), handle),
           Geometry.offset(point_at(finish), tangent_at(finish), -handle), point_at(finish)]
        end
      end

      module_function

      def combine(origin, first, second, first_weight, second_weight)
        [origin[0] + (first[0] * first_weight) + (second[0] * second_weight),
         origin[1] + (first[1] * first_weight) + (second[1] * second_weight)]
      end

      def cross(first, second) = (first[0] * second[1]) - (first[1] * second[0])

      def offset(point, direction, scale)
        [point[0] + (direction[0] * scale), point[1] + (direction[1] * scale)]
      end

      # The end angle reached by turning counterclockwise from +from+;
      # equal angles make a full turn.
      def counterclockwise(from, to)
        to += FULL while to <= from
        to
      end

      # The circle through three points, as an Oval, or nil when the points
      # are on one line.
      def circumcircle(points)
        denominator = 2 * rotations(points).sum { |point, following, _after| cross(point, following) }
        return nil if denominator.abs < Float::EPSILON

        centre = circumcentre(points, denominator)
        Oval.circle(centre, Math.hypot(*difference(points.first, centre)))
      end

      # Each point's squared length times the perpendicular of the side
      # opposite it, summed, over the denominator.
      def circumcentre(points, denominator)
        terms = rotations(points).map do |point, following, after|
          across, along = difference(following, after)
          weight = point.sum { |value| value**2 }
          [weight * along, -weight * across]
        end
        terms.transpose.map { |values| values.sum / denominator }
      end

      # Each point with the two that follow it, cyclically.
      def rotations(points) = points.each_index.map { |index| points.rotate(index) }

      def difference(first, second) = [first[0] - second[0], first[1] - second[1]]

      # The angles from the centre to the first and the last point of the
      # arc through +points+, ordered so that +bezier_arc+ passes through
      # the middle one.
      def three_point_angles(centre, points)
        start, through, finish = points.map { |point| Math.atan2(point[1] - centre[1], point[0] - centre[0]) }
        ccw_finish = counterclockwise(start, finish)
        return [start, ccw_finish] if counterclockwise(start, through) < ccw_finish

        [start, ccw_finish - FULL]
      end
    end
  end
end
