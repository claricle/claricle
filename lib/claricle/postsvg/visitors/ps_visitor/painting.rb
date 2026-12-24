# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Painting operator handlers. Each flushes the current path
        # through the SvgBuilder with the appropriate mode and color,
        # then resets the path.
        module Painting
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
            return if @path.empty?

            ctx = @graphics.current
            # Each saved state can retain the entire array copied by the next clip.
            consume_step!(ctx.clip_paths.length) if @recursion_depth.positive?
            path_d = @path.to_path_d(ctx.ctm)
            clip_id = @builder.register_clip_path(path_d)
            # Clipping preserves the current point, which may have moved since moveto.
            @graphics.update(clip_paths: ctx.clip_paths + [clip_id],
                             last_text_position: path_position)
            @path.reset
          end

          def visit_eoclip(_op, _ctx)
            visit_clip(nil, nil)
          end

          # The parser now types these operators. Keep reporting them as
          # dropped until the renderer supports rectangle painting and clipping.
          def visit_rectclip(operator, ctx)
            visit_unknown(operator, ctx)
          end

          def visit_rectfill(operator, ctx)
            visit_unknown(operator, ctx)
          end

          def visit_rectstroke(operator, ctx)
            visit_unknown(operator, ctx)
          end

          private

          # Emit the current path as a <path> element. Takes the current
          # CTM into account: when the CTM is not identity, wraps in a
          # <g transform="..."> and pre-decomposes the transform.
          def flush_path(mode)
            return if @path.empty?

            d = @path.to_path_d(@graphics.current.ctm)
            ctx = @graphics.current
            transform_str = build_transform_string(ctx)
            clip_id = ctx.clip_paths.last

            if transform_str
              @builder.open_group(transform: transform_str, clip_path_id: clip_id)
              emit_path(d, mode, ctx)
              @builder.close_group
            else
              emit_path(d, mode, ctx, clip_path_id: clip_id)
            end
          end

          def emit_path(d, mode, ctx, clip_path_id: nil)
            @builder.path(
              d: d, mode: mode,
              color: ctx.fill_color,
              stroke_color: ctx.stroke_color,
              stroke_width: ctx.stroke_width,
              line_cap: ctx.line_cap,
              line_join: ctx.line_join,
              dash: ctx.dash,
              clip_path_id: clip_path_id
            )
          end

          def build_transform_string(ctx)
            return nil if ctx.ctm.identity?

            decomp = ctx.ctm.decompose
            tx = decomp[:translate]
            sc = decomp[:scale]
            unless [tx[:x], tx[:y], decomp[:rotate], sc[:x], sc[:y]].all?(&:finite?)
              raise RenderError, "non-finite transformation"
            end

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
