# frozen_string_literal: true
require_relative "../compat"

module Claricle
  module Postsvg
    # A render-local cache of unscaled advances from caller-supplied font bytes.
    class FontMetrics
      def initialize(provider)
        @provider = provider
        @faces = {}
      end

      def advance(bytes, context)
        name = context.font_name
        face = @faces[name] ||= load_face(@provider.call(name))
        return unless face

        text = Encodings.decode(bytes, context.font_encoding) { return nil }
        face.advance(text, context.font_size)
      end

      private

      def load_face(bytes)
        return unless bytes

        Compat.require_delegate("fontisan")
        Compat.require_delegate("stringio")
        type = case bytes.byteslice(0, 4)
               when "OTTO" then Fontisan::OpenTypeFont
               when "\x00\x01\x00\x00", "true" then Fontisan::TrueTypeFont
               else return
               end
        Face.new(type.from_collection(StringIO.new(bytes, "rb"), 0))
      rescue Fontisan::Error, IOError, ArgumentError
        nil
      end

      class Face
        def initialize(font)
          @units = font.units_per_em
          @mapping = font.table("cmap")&.unicode_mappings
          # OpenType defines horizontal advances in hmtx even for CFF outlines.
          @cff = font.table("CFF ") unless font.table("hmtx")
          @accessor = Fontisan::GlyphAccessor.new(font)
          @widths = {}
        end

        def advance(text, size)
          return unless @mapping && @units&.positive?

          total = text.each_codepoint.sum { |code| advance_for(code) || (return nil) }
          total * size.to_f / @units
        rescue Fontisan::Error, IOError, ArgumentError
          # Fontisan validates lazy-loaded metric tables while measuring glyphs.
          nil
        end

        private

        def advance_for(code)
          id = @mapping[code]
          return unless id

          @widths[id] ||= if @cff
                            @cff.charstring_for_glyph(id)&.width
                          else
                            @accessor.metrics_for_id(id)&.fetch(:advance_width)
                          end
        end
      end
    end
  end
end
