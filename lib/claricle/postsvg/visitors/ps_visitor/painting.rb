# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Stroke and fill consume the current path. Clip and eoclip
        # intersect the clipping region without consuming the path.
        module Painting
          # Each use of a deduplicated clip can have its own transform.
          TransformedClip = Struct.new(:id, :ctm) do
            alias_method :to_s, :id
          end
          private_constant :TransformedClip

          def visit_stroke(_op, _ctx)
            flush_path(:stroke)
            clear_current_path
          end

          def visit_fill(_op, _ctx)
            flush_path(:fill)
            clear_current_path
          end

          def visit_eofill(_op, _ctx)
            flush_path(:fill)
            clear_current_path
          end

          def visit_clip(_op, _ctx)
            apply_clip(:nonzero)
          end

          def visit_eoclip(_op, _ctx)
            apply_clip(:evenodd)
          end

          private

          def apply_clip(rule)
            # Both rules yield an empty intersection for an empty path.
            if @path.empty?
              return @graphics.update(clip_paths: [@builder.register_clip_path("")])
            end

            ctx = @graphics.current
            # Each saved state can retain the entire array copied by the next clip.
            consume_step!(ctx.clip_paths.length) if @recursion_depth.positive?
            clip = @builder.register_clip_path(@path.to_path_d(ctx.ctm), rule: rule)
            clip = TransformedClip.new(clip, ctx.ctm).freeze unless ctx.ctm.identity?
            # Clipping preserves the current point, which may have moved since moveto.
            @graphics.update(clip_paths: ctx.clip_paths + [clip],
                             last_text_position: path_position)
          end

          def clip_matrix(clip)
            clip.is_a?(TransformedClip) ? clip.ctm : GraphicsContext::DEFAULTS.fetch(:ctm)
          end

          # Emit the current path as a <path> element. Takes the current
          # CTM into account: when the CTM is not identity, wraps in a
          # <g transform="...">.
          def flush_path(mode)
            return if @path.empty?

            d = @path.to_path_d(@graphics.current.ctm)
            ctx = @graphics.current
            paint = mode == :stroke ? ctx.stroke_color : ctx.fill_color
            transform_str = build_transform_string(ctx, paint)
            color = resolve_paint(paint, ctx.ctm)
            clip_id = ctx.clip_paths.last

            if transform_str
              @builder.open_group(transform: transform_str, clip_path_id: clip_id)
              emit_path(d, mode, ctx, color)
              @builder.close_group
            else
              emit_path(d, mode, ctx, color, clip_path_id: clip_id)
            end
          end

          def emit_path(d, mode, ctx, color, clip_path_id: nil)
            @builder.path(
              d: d, mode: mode,
              color: color,
              stroke_width: ctx.stroke_width,
              line_cap: ctx.line_cap,
              line_join: ctx.line_join,
              dash: ctx.dash,
              clip_path_id: clip_path_id
            )
          end

          def build_transform_string(ctx, paint)
            return nil if ctx.ctm.identity?

            decomp = ctx.ctm.decompose
            tx = decomp[:translate]
            sc = decomp[:scale]
            unless [tx[:x], tx[:y], decomp[:rotate], sc[:x], sc[:y]].all?(&:finite?)
              raise RenderError, "non-finite transformation"
            end

            # The path group must apply the same shear that resolve_paint
            # cancels on the gradient. Translate, rotate and scale omit it.
            return ctx.ctm.to_transform_string if paint.is_a?(Shading::PatternGradient) && !decomp[:skew][:x].zero?

            parts = []
            parts << "translate(#{FormatNumber.call(tx[:x])} #{FormatNumber.call(tx[:y])})" if tx[:x].abs > 1e-6 || tx[:y].abs > 1e-6
            parts << "rotate(#{FormatNumber.call(decomp[:rotate])})" if decomp[:rotate].abs > 1e-6
            if (sc[:x] - 1).abs > 1e-6 || (sc[:y] - 1).abs > 1e-6
              parts << "scale(#{FormatNumber.call(sc[:x])} #{FormatNumber.call(sc[:y])})"
            end
            parts.empty? ? nil : parts.join(" ")
          end
        end
      end
    end
  end
end
