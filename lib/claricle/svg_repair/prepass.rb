# frozen_string_literal: true

module Claricle
  module SvgRepair
    # The local, deterministic well-formedness fixes Claricle applies before
    # the eikogram remediation engine sees the document.
    module Prepass
      # XML 1.0 Char excludes C0 controls other than tab/LF/CR and the two
      # noncharacters below.
      ILLEGAL_XML_CHARACTERS = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/
      UTF8_BOM = "\xEF\xBB\xBF".b

      module_function

      # Returns [fixes, bytes]; the original object is returned untouched
      # when no fix applies.
      def run(bytes)
        return [[], bytes] unless utf8_text?(bytes)

        text, bom = split_utf8_bom(bytes)
        fixes = []
        text = repair_text(text, fixes)
        return [[], bytes] if fixes.empty?

        [fixes, bom + text.b]
      end

      def repair_text(text, fixes)
        text = remove_illegal_characters(text, fixes)
        text = fix_declaration_position(text, fixes)
        NamespaceDeclaration.add_missing_namespace(text, fixes)
      end

      def utf8_text?(bytes)
        non_utf8_bom = ["\xFE\xFF".b, "\xFF\xFE".b,
                        "\x00\x00\xFE\xFF".b, "\xFF\xFE\x00\x00".b]
        return false if bytes.start_with?(*non_utf8_bom)

        bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?
      end

      def split_utf8_bom(bytes)
        if bytes.start_with?(UTF8_BOM)
          return [bytes.byteslice(UTF8_BOM.bytesize..).force_encoding(Encoding::UTF_8),
                  UTF8_BOM]
        end

        [bytes.dup.force_encoding(Encoding::UTF_8), "".b]
      end

      def remove_illegal_characters(text, fixes)
        removed = []
        cleaned = text.gsub(ILLEGAL_XML_CHARACTERS) do |char|
          removed << char.ord
          ""
        end
        return text if removed.empty?

        fixes << illegal_character_fix(removed)
        cleaned
      end

      def illegal_character_fix(removed)
        fix("svg.illegal_character_removed",
            "Removed #{removed.length} character(s) not permitted by XML 1.0",
            "count" => removed.length,
            "codepoints" => removed.uniq.sort.map { |codepoint| format("U+%04X", codepoint) })
      end

      # Leading whitespace before `<?xml` is forbidden XML; the whitespace
      # is insignificant once the declaration is at the start.
      def fix_declaration_position(text, fixes)
        match = /\A([ \t\r\n]+)(<\?xml(?:\s|\?>))/.match(text)
        return text unless match

        fixes << declaration_fix(match[1].length)
        text[match[1].length..]
      end

      def declaration_fix(removed)
        fix("svg.xml_declaration_position",
            "Removed #{removed} leading whitespace character(s) before the XML declaration",
            "removed_characters" => removed)
      end

      def fix(code, message, details)
        Models::RepairFix.new(code: code, message: message, details: details)
      end

      private_class_method :repair_text, :remove_illegal_characters, :illegal_character_fix,
                           :fix_declaration_position, :declaration_fix, :fix
    end
  end
end
