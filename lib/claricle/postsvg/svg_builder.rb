# frozen_string_literal: true

module Claricle
  module Postsvg
    # Append-only SVG emitter. The Renderer / Visitors call methods on a
    # builder instance; #to_s finalizes and returns the SVG string.
    #
    # Determinism invariants:
    # - Two runs of the same input produce byte-equal output.
    # - IDs (clip1, grad1, pattern1) start at 1 on every SvgBuilder.new.
    # - Floats formatted through FormatNumber.
    # - <defs> block orders clipPaths, gradients, then patterns by
    #   registration order so output is reproducible.
    class SvgBuilder
      CLIP_PREFIX = "clip"
      GRADIENT_PREFIX = "grad"
      PATTERN_PREFIX = "pattern"

      # Optional per-render counter for Coverage.corpus_report.
      # @api private
      attr_writer :element_counts

      def initialize
        @buffer = String.new(capacity: 4096)
        @defs_buffer = String.new(capacity: 1024)
        @body_buffer = String.new(capacity: 4096)
        @clip_paths = {}     # [path_d, rule] -> id
        @gradients = {}      # signature -> id
        @patterns = {}       # signature -> id
        @next_clip_id = 1
        @next_gradient_id = 1
        @next_pattern_id = 1
        @svg_open = false
        @group_depth = 0
        @flip_y = nil
      end

      def open_svg(viewbox:, width:, height:)
        raise RenderError, "svg already open" if @svg_open

        @svg_open = true
        @viewbox = viewbox.to_s.split(/[\s,]+/).map(&:to_f)
        _, min_y, _, viewport_height = viewbox.to_s.split(/[\s,]+/)
        @flip_y = (2 * min_y.to_f) + (viewport_height || height).to_f
        @buffer << %(<?xml version="1.0" encoding="UTF-8"?>\n)
        @buffer << %(<svg xmlns="http://www.w3.org/2000/svg" )
        @buffer << %(viewBox="#{viewbox}" )
        @buffer << %(width="#{num(width)}" height="#{num(height)}">\n)
        count_element("svg")
        self
      end

      def open_y_flip_group
        open_group(transform: "translate(0 #{num(@flip_y)}) scale(1 -1)")
      end

      def open_group(transform: nil, clip_path_id: nil)
        attrs = +""
        attrs << %( transform="#{transform}") if transform
        attrs << %( clip-path="url(##{clip_path_id})") if clip_path_id
        @body_buffer << %(<g#{attrs}>\n)
        count_element("g")
        @group_depth += 1
        self
      end

      def close_group
        raise RenderError, "no open group" if @group_depth.zero?

        @body_buffer << %(</g>\n)
        @group_depth -= 1
        self
      end

      # Identical contours can enclose different areas under each winding rule.
      def register_clip_path(path_d, rule: :nonzero)
        key = [path_d, rule]
        return @clip_paths[key] if @clip_paths.key?(key)

        id = "#{CLIP_PREFIX}#{@next_clip_id}"
        @next_clip_id += 1
        @clip_paths[key] = id
        @defs_buffer << %(<clipPath id="#{id}"><path d="#{path_d}")
        @defs_buffer << ' clip-rule="evenodd"' if rule == :evenodd
        @defs_buffer << " /></clipPath>\n"
        count_element("clipPath")
        count_element("path")
        id
      end

      def register_linear_gradient(stops:, x1:, y1:, x2:, y2:, user_space: false, transform: nil)
        sig = gradient_signature("linear", stops, [x1, y1, x2, y2, user_space ? 1 : 0], transform)
        return @gradients[sig] if @gradients.key?(sig)

        id = "#{GRADIENT_PREFIX}#{@next_gradient_id}"
        @next_gradient_id += 1
        @gradients[sig] = id
        @defs_buffer << %(<linearGradient id="#{id}" )
        @defs_buffer << %(gradientUnits="userSpaceOnUse" ) if user_space
        @defs_buffer << %(gradientTransform="#{escape(transform)}" ) if transform
        @defs_buffer << %(x1="#{num(x1)}" y1="#{num(y1)}" )
        @defs_buffer << %(x2="#{num(x2)}" y2="#{num(y2)}">\n)
        stops.each do |stop|
          @defs_buffer << %(<stop offset="#{num(stop[:offset])}" )
          @defs_buffer << %(stop-color="#{color_attr(stop[:color])}" />\n)
          count_element("stop")
        end
        @defs_buffer << %(</linearGradient>\n)
        count_element("linearGradient")
        id
      end

      def register_radial_gradient(stops:, cx:, cy:, r:, fx: nil, fy: nil, fr: 0,
                                   user_space: false, transform: nil)
        fx ||= cx
        fy ||= cy
        sig = gradient_signature("radial", stops, [cx, cy, r, fx, fy, fr, user_space ? 1 : 0], transform)
        return @gradients[sig] if @gradients.key?(sig)

        id = "#{GRADIENT_PREFIX}#{@next_gradient_id}"
        @next_gradient_id += 1
        @gradients[sig] = id
        @defs_buffer << %(<radialGradient id="#{id}" )
        @defs_buffer << %(gradientUnits="userSpaceOnUse" ) if user_space
        @defs_buffer << %(gradientTransform="#{escape(transform)}" ) if transform
        @defs_buffer << %(fr="#{num(fr)}" ) unless fr.zero?
        @defs_buffer << %(cx="#{num(cx)}" cy="#{num(cy)}" r="#{num(r)}" )
        @defs_buffer << %(fx="#{num(fx)}" fy="#{num(fy)}">\n)
        stops.each do |stop|
          @defs_buffer << %(<stop offset="#{num(stop[:offset])}" )
          @defs_buffer << %(stop-color="#{color_attr(stop[:color])}" />\n)
          count_element("stop")
        end
        @defs_buffer << %(</radialGradient>\n)
        count_element("radialGradient")
        id
      end

      # shfill paints the clip, independent of the current path. Map the
      # viewport back into the user's coordinate system before painting.
      def shading_path(ctm, bbox: nil)
        polygon_path(shading_points(ctm, bbox))
      end

      # Clip the padded SVG paint server to the region that shfill paints.
      # Keep this separate from the shading BBox and the graphics clip so
      # their intersection is preserved.
      def register_shading_extent(ctm, type:, coords:, extend:)
        return if extend.all?

        points = shading_points(ctm)
        path = if type == 2
                 axial_extent(points, coords, extend)
               else
                 radial_extent(points, coords, extend)
               end
        register_clip_path(path)
      end

      def register_pattern(width:, height:, body_blocks:)
        sig = "pattern:#{width}:#{height}:#{body_blocks.join('|')}"
        return @patterns[sig] if @patterns.key?(sig)

        id = "#{PATTERN_PREFIX}#{@next_pattern_id}"
        @next_pattern_id += 1
        @patterns[sig] = id
        @defs_buffer << %(<pattern id="#{id}" )
        @defs_buffer << %(width="#{num(width)}" height="#{num(height)}" )
        @defs_buffer << %(patternUnits="userSpaceOnUse">\n)
        body_blocks.each { |b| @defs_buffer << b }
        @defs_buffer << %(</pattern>\n)
        count_element("pattern")
        id
      end

      # Emit a <path>. +mode+ is one of :fill, :stroke, :fill_and_stroke.
      def path(d:, mode:, color: nil, stroke_color: nil,
               stroke_width: nil, line_cap: nil, line_join: nil,
               dash: nil, clip_path_id: nil, fill_id: nil)
        if stroke_width && !stroke_width.finite?
          raise RenderError, "non-finite line width"
        end

        attrs = "d=\"#{d}\""

        attrs << case mode
                 when :fill
                   fill_attr(color, fill_id)
                 when :stroke
                   %( fill="none" stroke="#{color_attr(stroke_color || color)}")
                 when :fill_and_stroke
                   "#{fill_attr(color,
                                fill_id)} stroke=\"#{color_attr(stroke_color || color)}\""
                 else
                   %( fill="none" stroke="none")
                 end

        attrs << %( stroke-width="#{num(stroke_width)}") if stroke_width && stroke_width != 1.0
        attrs << %( stroke-linecap="#{line_cap}") if line_cap && line_cap != :butt
        attrs << %( stroke-linejoin="#{line_join}") if line_join && line_join != :miter
        attrs << %( stroke-dasharray="#{dash}") if dash
        attrs << %( clip-path="url(##{clip_path_id})") if clip_path_id

        @body_buffer << %(<path #{attrs} />\n)
        count_element("path")
        self
      end

      def text(content:, x:, y:, font_family:, font_size:, color:,
               transform: nil)
        raise RenderError, "non-finite text coordinate" unless x.finite? && y.finite?

        attrs = +""
        attrs << %( transform="#{transform}") if transform
        attrs << %( x="#{num(x)}" y="#{num(y)}")
        attrs << %( font-family="#{escape(font_family)}")
        attrs << %( font-size="#{num(font_size)}")
        attrs << %( fill="#{color_attr(color)}")
        @body_buffer << %(<text#{attrs}>#{escape(content)}</text>\n)
        count_element("text")
        self
      end

      def image(href:, x:, y:, width:, height:, transform: nil)
        attrs = +""
        attrs << %( transform="#{transform}") if transform
        attrs << %( x="#{num(x)}" y="#{num(y)}")
        attrs << %( width="#{num(width)}" height="#{num(height)}")
        attrs << %( href="#{escape(href)}")
        @body_buffer << %(<image#{attrs} />\n)
        count_element("image")
        self
      end

      def comment(text)
        @body_buffer << %(<!-- #{escape(text)} -->\n)
        self
      end

      def close_svg
        raise RenderError, "svg not open" unless @svg_open
        if @group_depth.positive?
          raise RenderError,
                "unclosed groups: #{@group_depth}"
        end

        unless @defs_buffer.empty?
          @buffer << "<defs>\n" << @defs_buffer << "</defs>\n"
          count_element("defs")
        end
        @buffer << @body_buffer
        @buffer << "</svg>\n"
        @svg_open = false
        self
      end

      def to_s
        raise RenderError, "svg not closed" if @svg_open

        @buffer.dup
      end

      # Expose internal buffers for testing only.
      def buffer_size
        @buffer.bytesize + @defs_buffer.bytesize + @body_buffer.bytesize
      end

      def registered_clip_count
        @clip_paths.size
      end

      def registered_gradient_count
        @gradients.size
      end

      private

      def count_element(name)
        @element_counts[name] += 1 if @element_counts
      end

      def shading_points(ctm, bbox = nil)
        x, y, width, height = @viewbox
        # Map the viewBox through the same Y-flip as open_y_flip_group.
        coordinates = bbox || [x, @flip_y - y - height,
                               x + width, @flip_y - y]
        x1, y1, x2, y2 = coordinates
        points = [[x1, y1], [x2, y1], [x2, y2], [x1, y2]]
        unless bbox
          inverse = ctm.invert
          points.map! { |px, py| inverse.apply_point(px, py).values_at(:x, :y) }
        end
        points
      end

      def polygon_path(points)
        return "" if points.empty?

        "M #{points.map { |point| point.map { |value| num(value) }.join(' ') }.join(' L ')} Z"
      end

      def axial_extent(points, coords, extend)
        x1, y1, x2, y2 = coords
        dx = x2 - x1
        dy = y2 - y1
        return "" if dx.zero? && dy.zero?

        points = clip_half_plane(points) { |x, y| ((x - x1) * dx) + ((y - y1) * dy) } unless extend[0]
        points = clip_half_plane(points) { |x, y| ((x2 - x) * dx) + ((y2 - y) * dy) } unless extend[1]
        polygon_path(points)
      end

      # Intersect a convex polygon with the positive side of a plane.
      def clip_half_plane(points)
        result = []
        points.each_with_index do |point, index|
          previous = points[index - 1]
          before = yield(*previous)
          after = yield(*point)
          if before.negative? != after.negative?
            weight = before.fdiv(before - after)
            result << previous.zip(point).map { |a, b| a + (weight * (b - a)) }
          end
          result << point unless after.negative?
        end
        result
      end

      def radial_extent(points, coords, extend)
        fx, fy, fr, cx, cy, r = coords
        # Use positive winding for the viewport even under a reflected CTM;
        # the initial circle has negative winding to cut a hole in it.
        area = points.each_with_index.sum do |(x, y), index|
          nx, ny = points[(index + 1) % points.length]
          (x * ny) - (nx * y)
        end
        points = points.reverse if area.negative?
        outer = extend[1] ? polygon_path(points) : circle_path(cx, cy, r, 1)
        return outer if extend[0] || fr.zero?

        "#{outer} #{circle_path(fx, fy, fr, 0)}"
      end

      def circle_path(x, y, radius, sweep)
        right = "#{num(x + radius)} #{num(y)}"
        left = "#{num(x - radius)} #{num(y)}"
        arc = "A #{num(radius)} #{num(radius)} 0 1 #{sweep}"
        "M #{right} #{arc} #{left} #{arc} #{right} Z"
      end

      def num(value)
        FormatNumber.call(value)
      end

      def color_attr(color)
        return "none" if color.nil?

        color.is_a?(Color) ? color.to_svg : color.to_s
      end

      def fill_attr(color, fill_id)
        return %( fill="url(##{fill_id})") if fill_id

        %( fill="#{color_attr(color)}")
      end

      def gradient_signature(kind, stops, coords, transform)
        stops_str = stops.map { |s| "#{s[:offset]}:#{color_attr(s[:color])}" }.join(",")
        "#{kind}|#{stops_str}|#{coords.map { |c| num(c) }.join(',')}|#{transform}"
      end

      def escape(text)
        text.to_s
          .gsub("&", "&amp;")
          .gsub("<", "&lt;")
          .gsub(">", "&gt;")
          .gsub('"', "&quot;")
          .gsub("'", "&#39;")
      end
    end
  end
end
