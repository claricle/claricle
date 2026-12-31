# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Canonical
      # Minimal XML reader for SVG: elements, attributes, text, CDATA,
      # comments, processing instructions and a DOCTYPE.
      class Parser
        NAME = %r{[^\s<>/=!?"']+}
        START_TAG = /<(#{NAME})/
        END_TAG = %r{</(#{NAME})\s*>}
        ATTRIBUTE = /\s*(#{NAME})\s*=\s*(?:"([^"]*)"|'([^']*)')/
        ENTITY_NAME = /[[:alpha:]_:][[:alnum:]_.:-]*/
        ENTITY = /&(?:#x([0-9a-fA-F]+)|#(\d+)|(#{ENTITY_NAME}));/
        QUOTED = /"[^"]*"|'[^']*'/
        EXTERNAL_ID = /(?:SYSTEM|PUBLIC\s+#{QUOTED})\s+#{QUOTED}/
        ENTITY_DECLARATION = /<!ENTITY\s+(#{ENTITY_NAME})\s+(?:"([^"]*)"|'([^']*)'|#{EXTERNAL_ID})\s*>/
        DOCTYPE_TOKEN = /<!--.*?-->|<\?.*?\?>|#{ENTITY_DECLARATION}|#{QUOTED}|[\[\]>]/m
        MARKED_ENTITY = /#{ENTITY_MARK}(#{ENTITY_NAME});/
        NAMED_ENTITIES = { "amp" => "&", "lt" => "<", "gt" => ">", "quot" => '"', "apos" => "'" }.freeze
        MAX_ENTITY_DEPTH = 16
        MAX_ENTITY_BYTES = 1024 * 1024

        def initialize(source)
          @scanner = StringScanner.new(source)
          @entities = {}
          @resolved = {}
          @remaining = MAX_ENTITY_BYTES
        end

        def parse
          prolog = []
          root = nil
          stack = []
          until @scanner.eos?
            if (text = @scanner.scan(/[^<]+/))
              # A literal '>' will be &gt; on the next pass.
              append_text(stack, decode(text), explicit: text.match?(/[&>]/))
            elsif @scanner.scan(/<!--.*?-->/m) || @scanner.scan(/<\?.*?\?>/m)
              next
            elsif @scanner.scan(/<!\[CDATA\[(.*?)\]\]>/m)
              append_text(stack, strip_illegal(@scanner[1]), explicit: true)
            elsif @scanner.check(/<!DOCTYPE\b/)
              prolog << read_doctype
            elsif @scanner.scan(END_TAG)
              close(stack, @scanner[1])
            elsif @scanner.scan(START_TAG)
              element = start_tag(@scanner[1])
              raise FormatError, "SVG has more than one root element" if stack.empty? && root

              (stack.empty? ? root = element : stack.last.children << element)
              stack << element unless @scanner.matched.end_with?("/>")
            else
              raise FormatError, "malformed SVG markup at byte #{@scanner.pos}"
            end
          end
          raise FormatError, "unclosed SVG element <#{stack.last.name}>" unless stack.empty?
          raise FormatError, "SVG has no root element" unless root

          [prolog, root]
        end

        private

        # Consume comments, processing instructions and quoted literals whole.
        # Only a declaration in the internal subset can define an entity.
        def read_doctype
          start = @scanner.pos
          subset = false
          while @scanner.skip_until(DOCTYPE_TOKEN)
            case @scanner.matched
            when "[" then subset = true
            when "]" then subset = false
            when ">"
              return @scanner.string.byteslice(start...@scanner.pos) unless subset
            else
              @entities[@scanner[1]] ||= @scanner[2] || @scanner[3] || :external if subset && @scanner[1]
            end
          end
          raise FormatError, "unclosed SVG DOCTYPE at byte #{start}"
        end

        def strip_illegal(text)
          bytes = text.b
          return text unless bytes.match?(SvgBuilder::ILLEGAL_XML_BYTES)

          bytes.gsub(SvgBuilder::ILLEGAL_XML_BYTES, "").force_encoding(Encoding::UTF_8)
        end

        def decode(text)
          text = strip_illegal(text)
          return text unless text.include?("&")

          text.gsub(ENTITY) do |reference|
            hex, decimal, name = Regexp.last_match.captures
            if name
              next NAMED_ENTITIES.fetch(name) { @entities.key?(name) ? "#{ENTITY_MARK}#{name};" : reference }
            end

            strip_illegal((hex ? hex.to_i(16) : decimal.to_i).chr(Encoding::UTF_8))
          rescue RangeError
            raise FormatError, "invalid SVG character reference #{reference}"
          end
        end

        # External identifiers are never fetched or used as replacement text.
        # Bound internal substitutions, including repeated uses of cached values.
        def resolve(text, depth = 0)
          return text unless text.include?(ENTITY_MARK)
          raise FormatError, "SVG entity nesting limit exceeded" if depth >= MAX_ENTITY_DEPTH

          text.gsub(MARKED_ENTITY) do |reference|
            name = Regexp.last_match(1)
            literal = @entities.fetch(name)
            next reference if literal == :external

            replacement = @resolved[name] ||= resolve(decode(literal), depth + 1)
            @remaining -= replacement.bytesize + 1
            raise FormatError, "SVG entity expansion limit exceeded" if @remaining.negative?

            replacement
          end
        end

        # Interpret whitespace policy, IDs and references by their XML value
        # without rewriting shared declarations or their uses in ordinary text.
        def attribute_value(element, name, raw)
          # XML normalises literal whitespace before decoding character references.
          raw = raw.tr("\t\n", " ") if raw.match?(/[\t\n]/)
          value = decode(raw)
          return value if NAMESPACE.match?(name) || !value.include?(ENTITY_MARK)

          expanded = resolve(value)
          return expanded if %w[xml:space id].include?(name)
          if References.animation?(element) && (name == "attributeName" || References::ANIMATION_VALUES.include?(name))
            return expanded
          end
          return expanded if References.attribute(name.split(":").last) || expanded.match?(/url\(/i)

          value
        end

        def start_tag(name)
          attributes = {}
          while @scanner.scan(ATTRIBUTE)
            attributes[@scanner[1]] = attribute_value(name, @scanner[1], @scanner[2] || @scanner[3])
          end
          raise FormatError, "malformed start tag <#{name}> at byte #{@scanner.pos}" unless @scanner.scan(%r{\s*/?>})

          Element.new(name, attributes, [])
        end

        def close(stack, name)
          open = stack.pop
          return if open&.name == name

          raise FormatError, "unexpected </#{name}> at byte #{@scanner.pos}"
        end

        def append_text(stack, text, explicit:)
          return if stack.empty? || text.empty?

          parent = stack.last
          parent.explicit_text = true if explicit
          text = resolve(text) if text.include?(ENTITY_MARK) && parent.name.split(":").last == "style"
          children = parent.children
          children.last.is_a?(String) ? children[-1] = children.last + text : children << text
        end
      end
    end
  end
end
