# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Shadings paint the current clip directly or supply paint for a pattern.
        module Shading
          Pattern = Struct.new(:dictionary, :matrix)
          PatternGradient = Struct.new(:type, :coords, :stops, :matrix)

          def visit_makepattern(_op, _ctx)
            matrix = pattern_matrix
            dictionary = @stack.pop
            unless matrix && pattern_dictionary?(dictionary)
              return drop_color_operator("makepattern", "invalid pattern operands")
            end

            ctm = @graphics.current.ctm
            matrix = ctm.multiply(matrix) unless ctm.identity?
            @stack << Pattern.new(dictionary, matrix).freeze
          end

          # Outside a Pattern space, setpattern first installs
          # [/Pattern currentcolorspace] (PLRM setpattern).
          def visit_setpattern(_op, _ctx)
            return drop_color_operator("setpattern") if @stack.empty?

            pattern = @stack.pop
            space = @graphics.current.color_space
            unless color_family(space) == "Pattern"
              space = ["Pattern", space || "DeviceGray"]
              @graphics.update(color_space: space)
            end
            apply_pattern(pattern, space)
          end

          def visit_shfill(_op, _ctx)
            return drop_color_operator("shfill") if @stack.empty?

            shading = @stack.pop
            ctx = @graphics.current
            extent_id = nil
            paint = shading_paint(shading, "shfill") do |type, coords, extend|
              extent_id = @builder.register_shading_extent(ctx.ctm, type: type, coords: coords, extend: extend)
            end
            return unless paint

            d = @builder.shading_path(ctx.ctm, bbox: shading_bbox(shading))
            emit_shading(d, paint, extent_id)
          end

          private

          def pattern_dictionary?(value)
            value.is_a?(Model::Literals::Dictionary) || value.is_a?(Hash)
          end

          def pattern_matrix
            return matrix_from_operand(@stack.pop) unless pattern_dictionary?(@stack.last)

            record_color_loss("makepattern", "missing matrix: using identity")
            Matrix.new
          end

          def shading_bbox(shading)
            bbox = color_numbers(color_value(shading, "BBox"))
            bbox if bbox&.size == 4
          end

          def emit_shading(d, paint, extent_id)
            ctx = @graphics.current
            clips = ctx.clip_paths.dup
            # A clip can live on the path only in the same coordinate system.
            path_clip = clips.pop if clips.any? && clip_matrix(clips.last).equal?(ctx.ctm)
            frame = open_shading_clips(clips)
            transform = shading_transform(frame, ctx.ctm)
            @builder.open_group(transform: transform) if transform
            @builder.open_group(clip_path_id: extent_id) if extent_id
            @builder.path(d: d, mode: :fill, color: paint, clip_path_id: path_clip)
            @builder.close_group if extent_id
            @builder.close_group if transform
            clips.size.times { @builder.close_group }
          end

          def open_shading_clips(clips)
            consume_step!(clips.size) if @recursion_depth.positive?
            frame = GraphicsContext::DEFAULTS.fetch(:ctm)
            clips.each do |clip|
              matrix = clip_matrix(clip)
              @builder.open_group(transform: shading_transform(frame, matrix), clip_path_id: clip)
              frame = matrix
            end
            frame
          end

          def shading_transform(from, to)
            return if from.equal?(to)

            # Each SVG group inherits its parent's transform. Express the
            # next absolute PostScript CTM relative to that parent.
            matrix = from.identity? ? to : @path.coordinate_mapping(to, from)
            matrix.to_transform_string unless matrix.identity?
          end

          def apply_pattern(pattern, space)
            if pattern.is_a?(Pattern)
              matrix = pattern.matrix
              pattern = pattern.dictionary
            end
            case numeric_value(color_value(pattern, "PatternType"))
            when 2
              set_paint(shading_paint(color_value(pattern, "Shading"), "setpattern", matrix))
            when 1
              apply_tiling_pattern(pattern, space)
            else
              unsupported_paint("setpattern", "pattern", "current color")
            end
          end

          def apply_tiling_pattern(pattern, space)
            if numeric_value(color_value(pattern, "PaintType") || 1) == 2
              base = color_array(space)&.at(1)
              set_paint(space_color(base, pop_components(base), "setpattern"))
              drop_color_operator("setpattern", "unsupported uncolored tiling pattern (PatternType 1): " \
                                                "using its underlying color")
            else
              set_paint(flat_fallback("setpattern", "colored tiling pattern (PatternType 1)"))
            end
          end

          def flat_fallback(feature, label)
            paint = @graphics.current.fill_color
            if paint.is_a?(Eikogram::Ps::Color)
              drop_color_operator(feature, "unsupported #{label}: using current color")
              paint
            else
              drop_color_operator(feature, "unsupported #{label}: using black")
              Eikogram::Ps::Color::BLACK
            end
          end

          def none_space?(space)
            %w[Separation DeviceN].include?(color_family(space)) &&
              colorant_names(space).all?("None")
          end

          def color_numbers(value)
            color_array(value)&.map { |number| numeric_value(number) }
          end

          def shading_paint(shading, feature, matrix = nil)
            type = numeric_value(color_value(shading, "ShadingType"))
            function = color_value(shading, "Function")
            space = color_value(shading, "ColorSpace")
            if none_space?(space)
              drop_color_operator(feature, "#{color_family(space)} None: no paint")
              return nil
            end

            coords = color_numbers(color_value(shading, "Coords"))
            if shading_gradient?(type, coords, function)
              coords, domain, extend = gradient_parameters(shading, type, coords)
              record_shading_losses(extend, function, feature)
              record_radial_geometry_loss(coords, feature) if type == 3
              stops = shading_stops(space, function, domain, feature)
              paint = gradient_paint(type, coords, stops, matrix)
              yield(type, coords, extend) if block_given?
              return paint
            end

            label = "shading type #{type}"
            first = color_numbers(color_value(function, "C0"))
            return flat_fallback(feature, label) unless first && space

            drop_color_operator(feature, "unsupported #{label}: using first stop color")
            space_color(space, first, feature)
          end

          def shading_gradient?(type, coords, function)
            # A missing FunctionType is not a gradient; numeric_value(nil)
            # would record a spurious operand loss.
            function_type = color_value(function, "FunctionType")
            return false if function_type.nil? || numeric_value(function_type) != 2

            case type
            when 2 then coords&.size == 4
            when 3 then radial_coordinates?(coords)
            else false
            end
          end

          def radial_coordinates?(coords)
            coords&.size == 6 && coords[2] >= 0 && coords[5] >= 0 &&
              (coords[2].positive? || coords[5].positive?)
          end

          # SVG expands from the focal circle to the outer circle. Keep the
          # endpoint colors and extension flags with their respective circles.
          def gradient_parameters(shading, type, coords)
            domain = shading_domain(shading)
            extend = shading_extend(shading)
            if type == 3 && coords[2] > coords[5]
              [coords.rotate(3), domain.reverse, extend.reverse]
            else
              [coords, domain, extend]
            end
          end

          def record_radial_geometry_loss(coords, feature)
            fx, fy, fr, cx, cy, r = coords
            return if Math.hypot(cx - fx, cy - fy) + fr <= r

            record_color_loss(
              feature, "unsupported radial shading geometry: approximating with an SVG radial gradient"
            )
          end

          def shading_extend(shading)
            flags = color_array(color_value(shading, "Extend")) || []
            [extend_flag?(flags[0]), extend_flag?(flags[1])]
          end

          # shfill clips SVG padding to the PS shading extent. Shading
          # patterns still use the paint server without an extent clip.
          def record_shading_losses(extend, function, feature)
            exponent = color_value(function, "N")
            if exponent && numeric_value(exponent) != 1
              record_color_loss(feature, "unsupported shading interpolation: using linear stops")
            end
            return if feature == "shfill" || extend.all?

            record_color_loss(feature, "unsupported shading Extend false: padding past the gradient ends")
          end

          # Inside a literal array, true is a Boolean::True operator node.
          def extend_flag?(flag)
            flag == true || flag.is_a?(Eikogram::Ps::Model::Operators::Boolean::True)
          end

          def shading_domain(shading)
            domain = color_numbers(color_value(shading, "Domain"))
            domain&.size == 2 ? domain : [0, 1]
          end

          # Stops are the type 2 function evaluated at the domain ends:
          # C0 + t^N * (C1 - C0).
          def shading_stops(space, function, domain, feature)
            first = color_numbers(color_value(function, "C0")) || [0]
            last = color_numbers(color_value(function, "C1")) || [1]
            exponent = numeric_value(color_value(function, "N") || 1)
            domain.each_with_index.map do |t, index|
              weight = shading_weight(t, exponent)
              values = first.zip(last).map { |c0, c1| c0 + (weight * ((c1 || c0) - c0)) }
              { offset: index,
                color: space_color(space, values, feature, record_tint: index.zero?) }
            end
          end

          def shading_weight(t, exponent)
            weight = t.to_f.clamp(0, 1)**exponent
            raise RenderError, "non-finite shading weight" unless weight.finite?

            weight
          end

          def gradient_paint(type, coords, stops, matrix)
            return PatternGradient.new(type, coords, stops, matrix).freeze if matrix

            "url(##{register_shading_gradient(type, coords, stops, nil)})"
          end

          # SVG user-space gradients inherit the painted element's transform.
          # Undo it for each use so the pattern stays in its makepattern frame.
          def resolve_paint(paint, ctm)
            return paint unless paint.is_a?(PatternGradient)

            matrix = ctm.identity? ? paint.matrix : @path.coordinate_mapping(paint.matrix, ctm)
            id = register_shading_gradient(paint.type, paint.coords, paint.stops, matrix)
            "url(##{id})"
          end

          def register_shading_gradient(type, coords, stops, matrix)
            transform = matrix.to_transform_string if matrix && !matrix.identity?
            if type == 2
              x1, y1, x2, y2 = coords
              @builder.register_linear_gradient(stops: stops, x1: x1, y1: y1,
                                                x2: x2, y2: y2, user_space: true, transform: transform)
            else
              fx, fy, fr, cx, cy, r = coords
              @builder.register_radial_gradient(stops: stops, cx: cx, cy: cy, r: r,
                                                fx: fx, fy: fy, fr: fr, user_space: true, transform: transform)
            end
          end
        end
      end
    end
  end
end
