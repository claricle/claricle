# frozen_string_literal: true

require "bigdecimal"
require "strscan"

module Claricle
  module Emfsvg
    # Opt-in post-processor that rewrites an SVG string into a canonical byte
    # form. The default renderer output keeps byte parity with libemf2svg; this
    # step is separate and never runs unless called.
    #
    #   Claricle::Emfsvg::Canonical.call(svg_string) # => canonical SVG string
    #
    # Rules (each one is idempotent, so call(call(x)) == call(x)):
    #
    # * Document: one fixed XML declaration (<?xml version="1.0" encoding="UTF-8"?>),
    #   then the root element, then a final LF. Comments and processing
    #   instructions are dropped. A DOCTYPE is preserved. Internal text entities
    #   are resolved for xml:space, IDs and their references. External entity
    #   references are preserved without fetching their contents. CR and CRLF become LF.
    # * Attribute order: xmlns, then xmlns:* sorted by prefix, then id, then
    #   every other attribute sorted by qualified name (byte order). Whitespace
    #   around "=" is dropped, so libemf2svg's `style ="..."` becomes `style="..."`.
    # * Numbers: in NUMBER_ATTRIBUTES and LIST_ATTRIBUTES every number is rounded
    #   half-even to PRECISION decimals, written without exponent, trailing zeros,
    #   a trailing dot or a "+" sign, and -0 becomes 0. List attributes (path
    #   data, points, transforms, viewBox, dash arrays) are re-tokenised: tokens
    #   are separated by one space, commas are dropped, and "(" / ")" bind to
    #   their neighbours, e.g. `translate(0 0)` and `M 1 1 L 2 2 Z`. Compact arc
    #   flags are split (`A10 10 0 0110 10` -> `A 10 10 0 0 1 10 10`).
    #   Dash lengths keep their units and percent signs. Expanding exponents
    #   by more than 1 MiB of extra integer digits per document raises FormatError.
    # * libemf2svg typos: a split second translate argument `0.00 00` is read as 0.
    # * style: declarations are trimmed and joined with ";" without a trailing ";".
    #   Numeric properties and dash arrays follow the same rules as attributes.
    # * Input: a binary string is read as UTF-8 bytes; invalid UTF-8 raises
    #   FormatError.
    # * IDs: renamed id1, id2, ... in document order; every url(#...) reference
    #   (quoted or not, in attributes and in <style> text; a rewritten one is
    #   written unquoted), static or animated href, CSS ID selector, SMIL timing reference
    #   and ARIA ID reference that names a known ID is rewritten. URI fragments
    #   are matched after decoding percent-encoded UTF-8 bytes once.
    #   A reference to an undefined ID is kept as written, and generated names
    #   skip it so it stays dangling.
    # * Elements: element and attribute names and namespace prefixes are kept.
    #   An element with no content is written as `<name/>`.
    # * Text: CDATA sections become escaped text. Only element-only SVG
    #   containers get line breaks and indentation stripped. Mixed content,
    #   foreign XML and xml:space="preserve" keep their whitespace. A character
    #   reference distinguishes explicit text from structural indentation.
    # * Escaping follows SvgBuilder: strip XML-illegal characters, escape & < >
    #   in text and also escape " in attributes.
    #   CR is written as &#13;. Attribute LF and TAB are written as &#10; and &#9;.
    module Canonical
      autoload :Parser, "claricle/emfsvg/canonical/parser"

      PRECISION = 4

      NUMBER_ATTRIBUTES = %w[
        x y x1 y1 x2 y2 cx cy r rx ry fx fy dx dy width height
        stroke-width stroke-miterlimit stroke-dashoffset font-size
        opacity fill-opacity stroke-opacity stop-opacity offset
      ].freeze

      LIST_ATTRIBUTES = %w[
        d points transform gradientTransform patternTransform viewBox stroke-dasharray
      ].freeze

      # Only reformat known SVG structure. Other vocabularies (in particular
      # metadata and foreignObject) can have significant text between tags.
      STRUCTURAL_ELEMENTS = %w[
        svg g defs symbol use switch a marker pattern clipPath mask
        linearGradient radialGradient filter path rect circle ellipse line
        polyline polygon image
      ].freeze

      XML_DECLARATION = %(<?xml version="1.0" encoding="UTF-8"?>\n)

      NUMBER = /[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/
      # Match CSS arguments and operands without touching digits in identifiers.
      CSS_NUMBER = %r{(?:\A|(?<=[\s,(*/]))#{NUMBER}}
      SIMPLE_NUMBER = /\A(-?)(\d+)(?:\.(\d{0,#{PRECISION}}))?\z/
      NAMESPACE = /\Axmlns(?::|\z)/
      CSS_STRING = /"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/m
      CSS_URL = /(?<![\w-])url\(\s*(#{CSS_STRING}|(?:\\.|[^()\s"'\\])+)\s*\)/i
      CSS_VALUE_TOKEN = %r{/\*.*?\*/|#{CSS_STRING}|#{CSS_URL}}m
      DECLARATION_TOKEN = /#{CSS_VALUE_TOKEN}|\\.|;/
      ARC_COMMANDS = %w[A a].freeze
      ARC_FLAG_POSITIONS = [3, 4].freeze
      # XML-illegal characters cannot survive decoding. Reserve one to mark
      # declared references, distinct from literal "&name;" in CDATA or text.
      ENTITY_MARK = "\x01"
      PARENTHESES = %w[( )].freeze
      TYPO_TRANSLATE = /\btranslate\s*\(\s*(#{NUMBER})(?:\s*,\s*|\s+)0\.00 00\s*\)/

      Element = Struct.new(:name, :attributes, :children, :explicit_text)

      # Use the same matches to reserve dangling names and to rewrite known IDs.
      module References
        ARIA = %w[aria-activedescendant aria-controls aria-describedby aria-details
                  aria-errormessage aria-flowto aria-labelledby aria-owns].freeze
        HREF = /\A\s*#\K\S+(?=\s*\z)/
        ANIMATION_VALUES = %w[from to by values].freeze
        TIMING = /(?:\A|(?<=;))\s*\K[[:alpha:]_][[:alnum:]_.:-]*(?=\.[[:alpha:]_])/
        CSS_ESCAPE = /\\(?:([0-9a-fA-F]{1,6})\s?|(.))/
        CSS_TOKEN = /#{CSS_VALUE_TOKEN}|@[\w-]+|[{};]|#(?:[[:alnum:]_-]|#{CSS_ESCAPE})+/

        def self.attribute(local)
          case local
          when "href" then HREF
          when "begin", "end" then TIMING
          when *ARIA then /\S+/
          end
        end

        def self.attribute_id(pattern, token)
          pattern == HREF ? fragment_id(token) : token
        end

        def self.animation?(element)
          %w[animate set].include?(element.split(":").last)
        end

        def self.animated_href?(node, name)
          ANIMATION_VALUES.include?(name) && animation?(node.name) &&
            node.attributes["attributeName"].to_s.strip.split(":").last == "href"
        end

        # A bare hash in an animation can also be a colour. Interpret it as
        # a fragment only when the animation targets an href attribute.
        def self.inline(node, name, value, &lookup)
          return stylesheet(value, inline: true, &lookup) unless animated_href?(node, name)

          parts = name == "values" ? split_semicolons(value) : [value]
          parts.map do |part|
            next stylesheet(part, inline: true, &lookup) unless HREF.match?(part)

            part.gsub(HREF) { |token| yield(fragment_id(token)) || token }
          end.join(";")
        end

        # CSS declarations and SMIL values can both contain URLs with semicolons.
        def self.split_semicolons(value)
          parts = []
          start = 0
          value.scan(DECLARATION_TOKEN) do
            match = Regexp.last_match
            next unless match[0] == ";"

            parts << value[start...match.begin(0)]
            start = match.end(0)
          end
          parts << value[start..]
        end

        # Fragments are URI components. A literal '+' is part of the ID.
        def self.fragment_id(token)
          return token unless token.include?("%")

          bytes = token.b.gsub(/%([0-9a-fA-F]{2})/) { Regexp.last_match(1).to_i(16).chr }
          bytes.force_encoding(Encoding::UTF_8)
          bytes if bytes.valid_encoding?
        end

        # A hash in a declaration can be a colour. Match selectors only in
        # rule headers, skipping comments and strings as complete tokens.
        def self.stylesheet(value, inline: false)
          return value if inline && !value.match?(/url\(/i)

          selectors = true
          at_rule = nil
          value.gsub(inline ? CSS_VALUE_TOKEN : CSS_TOKEN) do |token|
            if (url = Regexp.last_match(1))
              url = url[1...-1] if url.start_with?('"', "'")
              next token unless url.start_with?("#")

              target = yield fragment_id(css_id(url))
              next target ? "url(##{target})" : token
            end

            case token[0]
            when "{"
              selectors = %w[@media @supports @layer @container @scope].include?(at_rule)
              at_rule = nil
            when "}"
              selectors = true
            when "@"
              at_rule = token.downcase
            when ";"
              at_rule = nil
            when "#"
              next token unless selectors && !at_rule

              target = yield css_id(token)
              next "##{target}" if target
            end
            token
          end
        end

        def self.css_id(token)
          token.delete_prefix("#").gsub(CSS_ESCAPE) do
            Regexp.last_match(2) || Regexp.last_match(1).to_i(16).chr(Encoding::UTF_8)
          rescue RangeError
            "\uFFFD"
          end
        end
      end

      # One budget for all number-bearing attributes in a document.
      class NumberFormatter
        MAX_EXPANSION_BYTES = 1024 * 1024

        def initialize
          @remaining = MAX_EXPANSION_BYTES
        end

        def number(token)
          if (m = SIMPLE_NUMBER.match(token))
            integer = m[2].sub(/\A0+(?=\d)/, "")
            fraction = m[3].to_s.sub(/0+\z/, "")
            text = fraction.empty? ? integer : "#{integer}.#{fraction}"
            return text == "0" || m[1].empty? ? text : "-#{text}"
          end

          decimal_number(token)
        end

        private

        def decimal_number(token)
          literal = token.delete_prefix("+").sub(/\A(-?)\./, '\10.').sub(/\.(?=[eE]|\z)/, "")
          decimal = BigDecimal(literal)
          # BigDecimal keeps the exponent compact. Check the number of digits
          # to the left of the point before rounding or creating a fixed string.
          @remaining -= [decimal.exponent - token.bytesize, 0].max
          raise FormatError, "SVG number expansion limit exceeded" unless decimal.finite? && @remaining >= 0
          return "0" if decimal.exponent < -PRECISION

          text = decimal.round(PRECISION, BigDecimal::ROUND_HALF_EVEN).to_s("F")
          text = text.sub(/\.?0+\z/, "") if text.include?(".")
          text == "-0" ? "0" : text
        end
      end

      class << self
        def call(svg)
          prolog, root = Parser.new(utf8(svg).gsub(/\r\n?/, "\n")).parse
          ids = collect_ids(root)
          out = +XML_DECLARATION
          prolog.each { |doctype| out << doctype << "\n" }
          Writer.new(out, ids).element(root)
          out << "\n"
        end

        def number(token)
          NumberFormatter.new.number(token)
        end

        private

        # Binary strings (File.binread) are read as UTF-8 bytes; other
        # encodings are transcoded. Bytes that are not UTF-8 raise FormatError.
        def utf8(svg)
          text = svg.to_s
          text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
          text = text.encode(Encoding::UTF_8)
          raise FormatError, "SVG is not valid UTF-8" unless text.valid_encoding?

          text
        rescue EncodingError => e
          raise FormatError, "SVG cannot be read as UTF-8: #{e.message}"
        end

        # Defined IDs in document order map to id1, id2, ... A reference to an
        # undefined ID is written unchanged, so generated names skip every such
        # name; otherwise a dangling reference would start to point at an
        # unrelated renamed element.
        def collect_ids(root)
          defined = []
          referenced = []
          stack = [root]
          until stack.empty?
            node = stack.pop
            defined << node.attributes["id"] if node.attributes.key?("id")
            node.attributes.each do |name, value|
              next if name == "id" || NAMESPACE.match?(name)

              if (pattern = References.attribute(name.split(":").last))
                value.scan(pattern) { |token| referenced << References.attribute_id(pattern, token) }
                next
              end
              References.inline(node, name, value) do |id|
                referenced << id
                nil
              end
            end
            node.children.reverse_each do |child|
              if child.is_a?(Element)
                stack << child
              elsif node.name.split(":").last == "style"
                References.stylesheet(child) do |id|
                  referenced << id
                  nil
                end
              end
            end
          end
          generated_names(defined.uniq, (referenced - defined).to_h { |name| [name, true] })
        end

        def generated_names(defined, reserved)
          counter = 0
          defined.to_h do |id|
            counter += 1
            counter += 1 while reserved.key?("id#{counter}")
            [id, "id#{counter}"]
          end
        end
      end

      # Serialises the parsed tree in canonical form into an output buffer.
      class Writer
        def initialize(out, ids)
          @out = out
          @ids = ids
          @formatter = NumberFormatter.new
        end

        def element(node, mixed: false, space: "default")
          local = node.name.split(":").last
          mixed ||= !STRUCTURAL_ELEMENTS.include?(local)
          space = node.attributes.fetch("xml:space", space)
          preserve = mixed || space == "preserve" || text_value?(node.children)
          explicit = node.explicit_text && !preserve
          preserve ||= explicit
          children = content(node.children, preserve)
          @out << "<" << node.name
          attributes(node).each { |name, value| @out << " " << name << '="' << escape_attribute(value) << '"' }
          return @out << "/>" if children.empty?

          @out << ">"
          @out << "\n" unless preserve
          stylesheet = local == "style"
          children.each do |child|
            if child.is_a?(String)
              child = References.stylesheet(child) { |id| @ids[id] } if stylesheet
              @out << escape_text(child, explicit: explicit)
            else
              element(child, mixed: mixed, space: space)
            end
            @out << "\n" unless preserve
          end
          @out << "</" << node.name << ">"
        end

        private

        # A standalone text value has no inter-element indentation to remove.
        def text_value?(children)
          children.size == 1 && children.first.is_a?(String) && children.first.match?(/\S/)
        end

        def content(children, preserve)
          return children.reject { |child| child == "" } if preserve

          children.filter_map do |child|
            next child unless child.is_a?(String)

            stripped = child.strip
            stripped unless stripped.empty?
          end
        end

        def attributes(node)
          node.attributes
              .map { |name, value| [name, canonical_value(node, name, value)] }
              .sort_by { |name, _| attribute_key(name) }
        end

        def attribute_key(name)
          if name == "xmlns" then [0, ""]
          elsif name.start_with?("xmlns:") then [1, name]
          elsif name == "id" then [2, ""]
          else
            [3, name]
          end
        end

        def canonical_value(node, name, value)
          return value if NAMESPACE.match?(name)

          local = name.split(":").last
          return @ids.fetch(value, value) if name == "id"
          if (pattern = References.attribute(local))
            return value.gsub(pattern) { |token| @ids.fetch(References.attribute_id(pattern, token), token) }
          end
          # An entity can supply any part of a list or declaration, including
          # separators. Re-tokenising it would change the reference itself.
          return urls(value) if value.include?(ENTITY_MARK)
          return style(value) if local == "style"
          return list(local, value) if LIST_ATTRIBUTES.include?(local)
          return numbers(value.strip) if NUMBER_ATTRIBUTES.include?(local)

          References.inline(node, name, value) { |id| @ids[id] }
        end

        def urls(value)
          References.stylesheet(value, inline: true) { |id| @ids[id] }
        end

        def style(value)
          References.split_semicolons(urls(value)).filter_map do |declaration|
            property, separator, rest = declaration.partition(":")
            property = property.strip
            next if property.empty?
            next property if separator.empty?

            "#{property}:#{style_value(property.downcase, rest.strip)}"
          end.join(";")
        end

        def style_value(property, value)
          return dash_array(value) if property == "stroke-dasharray"
          return value unless NUMBER_ATTRIBUTES.include?(property) || property == "transform"

          numbers(value)
        end

        def numbers(value)
          value.gsub(CSS_NUMBER) { |token| @formatter.number(token) }
        end

        def dash_array(value)
          lengths = numbers(value)
          return lengths if lengths.include?("(") # Commas in CSS functions delimit arguments.

          lengths.gsub(/[\s,]+/, " ")
        end

        def list(local, value)
          return dash_array(value.strip) if local == "stroke-dasharray"
          return numbers(value.strip) if local == "transform" && value.match?(/\bvar\(/i)

          value = value.gsub(TYPO_TRANSLATE, 'translate(\1 0)') if local == "transform"
          word = local == "d" ? /[A-Za-z]/ : /[A-Za-z]+/
          scanner = StringScanner.new(value)
          out = +""
          glue = true
          command = nil
          argument = 0
          until scanner.skip(/[\s,]*/) && scanner.eos?
            flag = ARC_COMMANDS.include?(command) && ARC_FLAG_POSITIONS.include?(argument % 7)
            token = list_token(scanner, word, flag)
            if token.match?(/\A[A-Za-z]/)
              command = token
              argument = 0
            elsif !PARENTHESES.include?(token)
              argument += 1
            end
            if PARENTHESES.include?(token)
              out << token
              glue = token == "("
            else
              out << " " unless glue
              out << token
              glue = false
            end
          end
          out
        end

        # An arc's large-arc and sweep flags are one character each and may be
        # written without separators (`0110 10` is 0, 1, 10, 10).
        def list_token(scanner, word, flag)
          (flag && scanner.scan(/[01]/)) ||
            scanner.scan(NUMBER)&.then { |n| @formatter.number(n) } ||
            scanner.scan(word) || scanner.getch
        end

        # A conforming XML reader would replace literal attribute LF and TAB
        # with spaces. Escape them here, keeping text nodes unchanged.
        def escape_attribute(value)
          escape_text(value).gsub('"', "&quot;").gsub("\n", "&#10;").gsub("\t", "&#9;")
        end

        def escape_text(value, explicit: false)
          escaped = value.gsub("&", "&amp;").gsub(ENTITY_MARK, "&")
                         .gsub("<", "&lt;").gsub(">", "&gt;").gsub("\r", "&#13;")
          # After CDATA delimiters disappear, keep one character reference so
          # a second parse can still distinguish the run from indentation.
          return escaped unless explicit && !escaped.include?("&")

          escaped.sub(/\A./m) { |char| "&##{char.ord};" }
        end
      end
    end
  end
end
