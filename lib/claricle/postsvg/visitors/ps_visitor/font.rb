# frozen_string_literal: true
require_relative "../../../compat"

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Font and text operator handlers. Each pops from the RUNTIME
        # stack (not the AST) so chained font setup works:
        #
        #   /Helvetica findfont 18 scalefont setfont
        #
        # pushes a FontRef after findfont, scales it after scalefont,
        # installs it after setfont.
        module Font
          # Tracks the current font for later +show+. The visitor
          # pushes FontRef value objects onto the stack.
          FontRef = Struct.new(:name, :size, :encoding, :literal, keyword_init: true) do
            def initialize(name:, size:, encoding: "StandardEncoding", literal: nil)
              super
              freeze
            end

            def dictionary
              { "FontName" => name, "Encoding" => encoding }
            end
          end

          def visit_findfont(op, _ctx)
            operand = op.name.is_a?(Model::Computed) ? @stack.pop : op.name
            name = string_value(operand) || normalize_key(operand)
            font = @defined_fonts&.[](name)
            if font
              @stack.pop if font_literal_on_stack?(op.name)
              @stack << font
            else
              # Keep the literal for ordinary selection until a font copy consumes it.
              @stack << FontRef.new(name: name, size: nil, literal: op.name)
            end
          end

          def visit_scalefont(op, _ctx)
            # An unresolved executable name leaves the font on top with no runtime size.
            size = @stack.last.is_a?(FontRef) ? op.size : pop_runtime_number
            raise RenderError, "non-finite font size" unless size.finite?

            size = size.to_i unless options.font_provider
            font = @stack.pop
            base = if font.is_a?(FontRef)
                     font
                   else
                     FontRef.new(name: "Helvetica",
                                 size: nil)
                   end
            @stack << FontRef.new(name: base.name, size: size.to_f, encoding: base.encoding)
          end

          def visit_setfont(_op, _ctx)
            font = @stack.pop
            ref = if font.is_a?(FontRef)
                    font
                  else
                    FontRef.new(name: "Helvetica",
                                size: 12.0)
                  end
            @graphics.update(font_name: ref.name || "Helvetica",
                             font_size: ref.size || 12.0, font_encoding: ref.encoding)
          end

          def visit_show(_op, _ctx)
            position = @path.empty? ? @graphics.current.last_text_position : path_position
            raise RenderError, "show: nocurrentpoint" unless position

            text = decode_show(text_value(@stack.pop))
            return show_text(text, position) unless options.text == :path

            glyphs, reason = outline_run(text)
            return show_outline(glyphs, position) if glyphs

            record_font_loss("show", reason, "text not converted to paths")
            # Keep the current point with zero advance, as stringwidth does
            # when metrics are unavailable.
            emit_text(text, position)
          end

          def visit_xyshow(_op, _ctx)
            @ledger.record(direction: :ps_to_svg, feature: "xyshow",
                           kind: :dropped, detail: "not yet implemented")
            @builder.comment("xyshow: not yet implemented")
          end

          def visit_stringwidth(_op, _ctx)
            bytes = text_value(@stack.pop)
            if options.font_provider
              @font_metrics ||= FontMetrics.new(options.font_provider)
              advance = @font_metrics.advance(bytes, @graphics.current)
              return @stack.push(advance, 0) if advance
            end
            return path_stringwidth(bytes) if options.text == :path

            @ledger.record(direction: :ps_to_svg, feature: "stringwidth",
                           kind: :approximated,
                           detail: "font metrics unavailable; using zero advance")
            @stack.push(0, 0)
          end

          def visit_charpath(_op, _ctx)
            return append_charpath if options.font_provider || options.text == :path

            drop_charpath("requires font metrics")
          end

          private

          def font_literal_on_stack?(operand)
            case operand
            when Model::Literals::Name then @stack.last.equal?(operand)
            when Model::Literals::StringLiteral then @stack.last.equal?(operand.value)
            end
          end

          # Recognize only the dictionary copy idiom. Other forall bodies
          # must not silently install a font in the current dictionary.
          def font_copy_procedure?(procedure)
            return false unless procedure.is_a?(Model::Literals::Procedure)

            font_copy_tokens(procedure) == [1, "index", "FID", "ne", ["def"], %w[pop pop], "ifelse"]
          end

          # DSC markers are comments the parser keeps in the body; they are not
          # part of the idiom, so they do not contribute a token.
          def font_copy_tokens(procedure)
            procedure.body.each_with_object([]) do |node, tokens|
              next if node.is_a?(Model::Program::DSCMarker)

              tokens << case node
                        when Model::Literals::Procedure then font_copy_tokens(node)
                        when Model::Literals::Name, Model::Literals::Number then node.value
                        when Model::Operator then node.keyword
                        end
            end
          end

          def handle_font_keyword(keyword)
            if keyword == "definefont"
              register_font
            elsif Encodings::TABLES.key?(keyword) && encoding_assignment?
              @stack << keyword
            end
          end

          def encoding_assignment?(key = @stack.last)
            key.is_a?(Model::Literals::Name) && key.value == "Encoding" && @dict_stack.last.key?("FontName")
          end

          def register_font
            name, dict = @stack.last(2)
            return unless name.is_a?(Model::Literals::Name) && dict.is_a?(Hash)
            return unless dict["FontName"] && Encodings::TABLES.key?(dict["Encoding"])

            @stack.pop(2)
            font = FontRef.new(name: dict["FontName"], size: nil, encoding: dict["Encoding"])
            @defined_fonts ||= {}
            @defined_fonts[name.value] = font
            @stack << font
          end

          def decode_show(bytes, feature = "show")
            # Each unmapped byte can create a ledger entry as well as SVG text.
            consume_step!(bytes.bytesize)
            encoding = @graphics.current.font_encoding
            Encodings.decode(bytes, encoding) do |byte|
              @ledger.record(direction: :ps_to_svg, feature: feature, kind: :approximated,
                             detail: format("%s has no mapping for 0x%02X, using U+FFFD", encoding, byte))
            end
          end

          def text_value(text)
            string_value(text) || text.to_s
          end

          def path_position
            { x: @path.current_x, y: @path.current_y }
          end

          def show_text(text, pos)
            emit_text(text, pos)
            # Keep the saved text origin with zero advance when metrics are unavailable.
            @path.reset
            @graphics.update(last_text_position: pos)
          end

          def emit_text(text, pos)
            ctm = @graphics.current.ctm
            screen_pos = ctm.apply_point(pos[:x], pos[:y])
            # SVG y is inverted relative to PS — the Y-flip wrapper
            # group already flips the whole body, so we emit a
            # scale(1 -1) per <text> to undo the flip for text only.
            color = resolve_paint(@graphics.current.fill_color, Matrix.new(d: -1))
            @builder.text(
              content: text,
              x: screen_pos[:x],
              y: -screen_pos[:y],
              font_family: @graphics.current.font_name,
              font_size: @graphics.current.font_size,
              color: color || Eikogram::Ps::Color::BLACK,
              transform: "scale(1 -1)",
            )
          end

          def path_stringwidth(bytes)
            glyphs, reason = outline_run(bytes, outlines: false)
            if glyphs
              @stack.push(glyphs.sum(&:last), 0)
            else
              record_font_loss("stringwidth", reason, "using zero advance")
              @stack.push(0, 0)
            end
          end

          def append_charpath
            @stack.pop # charpath's stroke flag
            text = text_value(@stack.pop)
            return if @path.empty?

            text = decode_show(text, "charpath") if options.font_provider
            glyphs, reason = outline_run(text)
            return advance_text_position(*append_glyphs(glyphs, path_position)) if glyphs

            drop_charpath("unsupported font #{@graphics.current.font_name}: #{reason}, glyph outlines dropped")
          end

          def drop_charpath(detail)
            @ledger.record(direction: :ps_to_svg, feature: "charpath",
                           kind: :dropped, detail: detail)
            @builder.comment("charpath: requires font metrics")
          end

          def show_outline(glyphs, position)
            endpoint = paint_glyphs(glyphs, position)
            advance_text_position(*endpoint)
          end

          def paint_glyphs(glyphs, position)
            original_path = @path
            @path = PathState.new
            @path.move_to(*position.values_at(:x, :y))
            endpoint = append_glyphs(glyphs, position)
            @path.move_to(*endpoint)
            flush_path(:fill) if glyphs.any? { |commands, _| !commands.empty? }
            endpoint
          ensure
            @path = original_path
          end

          def append_glyphs(glyphs, position)
            x, y = position.values_at(:x, :y)
            @path.matrix ||= @graphics.current.ctm
            glyphs.each do |commands, advance|
              commands.each { |type, *coords| append_glyph_command(type, coords, x, y) }
              x += advance
            end
            [x, y]
          end

          def advance_text_position(x, y)
            @path.move_to(x, y)
            @graphics.update(last_text_position: { x: x, y: y })
          end

          def append_glyph_command(type, coords, x, y)
            points = coords.each_slice(2).flat_map { |px, py| [x + px, y + py] }
            case type
            when :move_to then @path.move_to(*points)
            when :line_to then @path.line_to(*points)
            when :curve_to then glyph_curve(points)
            when :close_path then @path.close
            end
          end

          def glyph_curve(points)
            return @path.curve_to(*points) if points.size == 6

            # Convert TrueType quadratic segments to the same cubics as curveto.
            cx, cy, x, y = points
            @path.curve_to(
              cubic_control(@path.current_x, cx), cubic_control(@path.current_y, cy),
              cubic_control(x, cx), cubic_control(y, cy), x, y
            )
          end

          def cubic_control(endpoint, control)
            endpoint + ((control - endpoint) * 2.0 / 3)
          end

          def outline_run(text, outlines: true)
            name = @graphics.current.font_name || "Helvetica"
            if outlines && options.font_provider
              run = provider_outline_run(name, text)
              return run if run
            end

            path = options.fonts[name]
            return [nil, "no font mapping"] unless path

            build_glyph_run(load_outline_font(path), text, outlines)
          rescue Fontisan::InvalidFontError, SystemCallError, IOError, RuntimeError, ArgumentError, TypeError => e
            # Fontisan can parse glyph and metric tables after loading the font.
            raise RenderError, "cannot read font #{name.inspect} at #{path.inspect}: #{e.message}"
          rescue Fontisan::Error
            [nil, "font outlines or metrics unavailable"]
          end

          def provider_outline_run(name, text)
            Compat.require_delegate("fontisan")
            @provider_fonts ||= {}
            font = @provider_fonts[name] ||= read_provider_font(name)
            return unless font

            build_glyph_run(font, text, true)
          rescue Fontisan::Error, IOError, ArgumentError, TypeError, RuntimeError
            [nil, "font outlines or metrics unavailable"]
          end

          def read_provider_font(name)
            bytes = options.font_provider.call(name)
            return unless bytes

            Compat.require_delegate("stringio")
            type = case bytes.byteslice(0, 4)
                   when "OTTO" then Fontisan::OpenTypeFont
                   when "\x00\x01\x00\x00", "true" then Fontisan::TrueTypeFont
                   else return
                   end
            type.from_collection(StringIO.new(bytes, "rb"), 0)
          rescue KeyError
            nil
          end

          def build_glyph_run(font, text, outlines)
            return [nil, "font format does not expose scalable outlines"] unless font.respond_to?(:units_per_em)

            accessor = Fontisan::GlyphAccessor.new(font)
            reason = outline_restriction(accessor) if outlines
            return [nil, reason] if reason

            scale = @graphics.current.font_size.to_f / font.units_per_em
            glyphs = text.codepoints.map { |codepoint| font_glyph(accessor, codepoint, scale, outlines) }
            return [nil, "glyph metrics unavailable"] if glyphs.any?(&:nil?)

            [glyphs, nil]
          end

          def load_outline_font(path)
            Compat.require_delegate("fontisan")
            @outline_fonts ||= {}
            @outline_fonts[path] ||= read_outline_font(path)
          end

          def read_outline_font(path)
            font = Fontisan::FontLoader.load(path, mode: :full, lazy: false)
            if font.is_a?(Fontisan::SfntFont)
              font.tables.each do |entry|
                tag = entry.tag.to_s
                next if font.table_data(tag).to_s.bytesize == entry.table_length

                raise Fontisan::InvalidFontError, "truncated #{tag.inspect} table"
              end
            end
            font
          end

          def outline_restriction(accessor)
            return "font format does not expose scalable outlines" unless accessor.truetype? || accessor.cff?

            flags = accessor.font.table("OS/2")&.fs_type.to_i
            "embedding permissions prohibit outlines" if flags.anybits?(0x0202)
          end

          def font_glyph(accessor, codepoint, scale, outlines)
            metrics = accessor.metrics_for_char(codepoint)
            return unless metrics

            commands = outlines ? glyph_commands(accessor, codepoint) : []
            [commands.map { |type, *coords| [type, *coords.map { |n| n * scale }] },
             metrics.fetch(:advance_width) * scale]
          end

          def glyph_commands(accessor, codepoint)
            return cff_commands(accessor.font, codepoint) if accessor.cff?

            accessor.outline_for_codepoint(codepoint)&.to_commands || []
          end

          def cff_commands(font, codepoint)
            # Read the CharString directly to keep its cubic curves.
            glyph_id = font.table("cmap").unicode_mappings.fetch(codepoint)
            charstring = font.table("CFF ").charstring_for_glyph(glyph_id)
            commands = []
            (charstring&.path || []).each do |cmd|
              commands << [:close_path] if cmd[:type] == :move_to && !commands.empty?
              commands << cff_command(cmd)
            end
            commands << [:close_path] unless commands.empty?
            commands
          end

          def cff_command(cmd)
            keys = cmd[:type] == :curve_to ? %i[x1 y1 x2 y2 x y] : %i[x y]
            [cmd[:type], *cmd.values_at(*keys)]
          end

          def record_font_loss(feature, reason, fallback)
            @ledger.record(direction: :ps_to_svg, feature: feature,
                           kind: :approximated,
                           detail: "unsupported font #{@graphics.current.font_name}: #{reason}, #{fallback}")
          end
        end
      end
    end
  end
end
