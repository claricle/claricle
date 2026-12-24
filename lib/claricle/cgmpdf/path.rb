# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # A path in VDC, built first and emitted onto the canvas later, so the
    # same outline can be filled and then stroked, and an empty one can be
    # skipped before any operator is written.
    class Path
      def initialize
        @commands = []
      end

      def empty? = @commands.empty?

      def move(point) = add(:move_to, point)

      def line(point) = add(:line_to, point)

      def close = add(:close_path)

      def polyline(points, close: false)
        move(points.first)
        points.drop(1).each { |point| line(point) }
        close ? self.close : self
      end

      # Appends the arc of +oval+ (a Geometry::Oval) from angle +from+ to
      # +to+, starting a new subpath.
      def arc(oval, from, to)
        move(oval.point_at(from))
        oval.bezier_arc(from, to).each { |segment| add(:curve_to, *segment) }
        self
      end

      def emit(canvas, frame)
        @commands.each do |operator, *points|
          canvas.public_send(operator, *points.flatten.map { |value| frame.vdc_number(value) })
        end
      end

      private

      def add(operator, *points)
        @commands << [operator, *points]
        self
      end
    end
  end
end
