# frozen_string_literal: true

module Claricle
  module Postsvg
    # PostScript strings contain character codes, one byte per glyph.
    # Undefined slots stay nil so the caller can report the loss.
    module Encodings
      # Every table here is GLOBAL READ-ONLY: built at require, deep-frozen,
      # shared with every Ractor.
      ASCII = Ractor.make_shareable((32..126).to_h { |byte| [byte, byte.chr] })
      STANDARD = Ractor.make_shareable(ASCII.merge(
        39 => "’", 96 => "‘",
        161 => "¡", 162 => "¢", 163 => "£", 164 => "⁄", 165 => "¥", 166 => "ƒ",
        167 => "§", 168 => "¤", 169 => "'", 170 => "“", 171 => "«", 172 => "‹",
        173 => "›", 174 => "ﬁ", 175 => "ﬂ", 177 => "–", 178 => "†", 179 => "‡",
        180 => "·", 182 => "¶", 183 => "•", 184 => "‚", 185 => "„", 186 => "”",
        187 => "»", 188 => "…", 189 => "‰", 191 => "¿", 193 => "`", 194 => "´",
        195 => "ˆ", 196 => "˜", 197 => "¯", 198 => "˘", 199 => "˙", 200 => "¨",
        202 => "˚", 203 => "¸", 205 => "˝", 206 => "˛", 207 => "ˇ", 208 => "—",
        225 => "Æ", 227 => "ª", 232 => "Ł", 233 => "Ø", 234 => "Œ", 235 => "º",
        241 => "æ", 245 => "ı", 248 => "ł", 249 => "ø", 250 => "œ", 251 => "ß"
      ))
      # Both vectors name space and hyphen at 160 and 173.
      WESTERN = Ractor.make_shareable((160..255).to_h { |byte| [byte, byte.chr(Encoding::UTF_8)] }
        .merge(160 => " ", 173 => "-"))
      LATIN1 = Ractor.make_shareable(ASCII.merge(WESTERN).merge(
        39 => "’", 45 => "−", 96 => "‘", 144 => "ı", 145 => "`", 146 => "´",
        147 => "ˆ", 148 => "˜", 149 => "¯", 150 => "˘", 151 => "˙", 152 => "¨",
        154 => "˚", 155 => "¸", 157 => "˝", 158 => "˛", 159 => "ˇ"
      ))
      WIN_ANSI = Ractor.make_shareable(ASCII.merge(WESTERN).merge(
        127 => "•", 129 => "•", 141 => "•", 143 => "•", 144 => "•", 157 => "•",
        128 => "€", 130 => "‚", 131 => "ƒ", 132 => "„", 133 => "…", 134 => "†",
        135 => "‡", 136 => "ˆ", 137 => "‰", 138 => "Š", 139 => "‹", 140 => "Œ",
        142 => "Ž", 145 => "‘", 146 => "’", 147 => "“", 148 => "”", 149 => "•",
        150 => "–", 151 => "—", 152 => "˜", 153 => "™", 154 => "š", 155 => "›",
        156 => "œ", 158 => "ž", 159 => "Ÿ"
      ))
      TABLES = Ractor.make_shareable({
        "StandardEncoding" => STANDARD,
        "ISOLatin1Encoding" => LATIN1,
        "WinAnsiEncoding" => WIN_ANSI,
      })

      def self.decode(bytes, encoding)
        table = TABLES.fetch(encoding)
        bytes.each_byte.with_object(+"") do |byte, text|
          text << table.fetch(byte) do
            yield byte
            "�"
          end
        end
      end
    end
  end
end
