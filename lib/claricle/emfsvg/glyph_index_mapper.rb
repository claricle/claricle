# frozen_string_literal: true
require_relative "../compat"

module Claricle
  module Emfsvg
    # Maps glyph indices to Unicode codepoints using an explicit font
    # provider's cmap table. The provider responds to call(family) with
    # font bytes, which fontisan parses; no host font lookup is performed.
    #
    # The reverse cmap is cached per (font_family, weight, italic) triple
    # since parsing the cmap is expensive and the same font is typically
    # referenced many times.
    class GlyphIndexMapper
      ETO_GLYPH_INDEX = 0x0010 # per MS-WMF ExtTextOutOptions

      # Hebrew/Arabic charsets that need RTL reversal after mapping.
      HEBREW_CHARSET = 177
      ARABIC_CHARSET = 178

      def initialize(font_provider: nil)
        @font_provider = font_provider
        @cache = {}
      end

      # Map an array of glyph indices to a UTF-8 string using the
      # font's reverse cmap. Mirrors libemf2svg's fontindex_to_utf8
      # + text_convert:
      #
      # 1. Build UTF-8 string with null chars (U+0000) for unmapped glyphs.
      # 2. If charset is Hebrew/Arabic, reverse the string (Ruby's
      #    String#reverse correctly handles multibyte UTF-8 chars).
      # 3. Truncate at the first null char — matches fprintf %s behavior.
      #
      # This means: for RTL languages, if ANY glyph is unmapped, the
      # reversed string may start with null → empty output.
      def map(glyph_ids, font_family:, weight:, italic:, charset:)
        reverse_map = build_reverse_map(font_family, weight, italic)
        return nil unless reverse_map

        codepoints = glyph_ids.map { |gid| reverse_map[gid] || 0 }
        utf8 = codepoints.pack("U*")

        utf8 = utf8.reverse if [HEBREW_CHARSET, ARABIC_CHARSET].include?(charset)

        null_pos = utf8.index("\x00")
        utf8 = utf8[0, null_pos] if null_pos

        utf8
      end

      private

      def build_reverse_map(font_family, weight, italic)
        # Providers can distinguish spellings, including on a cached miss.
        key = [font_family&.dup, weight, italic]
        return @cache[key] if @cache.key?(key)

        unless @font_provider
          warn "emfsvg: cannot map glyph indices for #{font_family.inspect}: no font provider"
          return @cache[key] = nil
        end
        return @cache[key] = nil if font_family.nil? || font_family.empty?

        begin
          bytes = @font_provider.call(font_family)
          reverse_map = bytes && parse_cmap_reverse(bytes)
          @cache[key] = reverse_map
        rescue StandardError
          @cache[key] = nil
        end
      end

      # Parse a font's cmap table from bytes and build a reverse map
      # {glyph_id => codepoint}. Uses fontisan's Cmap parser.
      def parse_cmap_reverse(bytes)
        Compat.require_delegate("fontisan")
        bytes = bytes.b
        num_tables = bytes[4, 2].unpack1("n").to_i
        cmap_offset = cmap_length = nil
        (0...num_tables).each do |i|
          off = 12 + (i * 16)
          tag = bytes[off, 4]
          next unless tag == "cmap"

          cmap_offset = bytes[off + 8, 4].unpack1("N")
          cmap_length = bytes[off + 12, 4].unpack1("N")
          break
        end
        return nil unless cmap_offset

        cmap_bytes = bytes[cmap_offset, cmap_length]
        cmap = Fontisan::Tables::Cmap.read(cmap_bytes)
        forward = cmap.unicode_mappings
        forward.each_with_object({}) do |(cp, gid), h|
          # Last codepoint wins (matches FreeType's FT_Get_Next_Char).
          h[gid] = cp
        end
      rescue LoadError, StandardError
        nil
      end
    end
  end
end
