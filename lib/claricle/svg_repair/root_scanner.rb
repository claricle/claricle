# frozen_string_literal: true

module Claricle
  module SvgRepair
    # Finds the root start tag by skipping the prolog (XML declaration,
    # comments, processing instructions, DOCTYPE with an optional internal
    # subset and other declarations). Small and regex-driven so the
    # well-formedness pre-pass stays independent of a strict XML parser.
    module RootScanner
      PROLOG_TOKEN = /
        \G(?:
          <\?.*?\?>
          | <!--.*?-->
          | <!DOCTYPE(?:[^\["'>]|"[^"]*"|'[^']*'|\[(?:[^\]"']|"[^"]*"|'[^']*')*\])*>
          | <![^>]*>
        )
      /mix
      TAG_BODY = /\G(?:[^"'>]|"[^"]*"|'[^']*')*>/
      QNAME = %r{\A<\s*([^\s/>]+)}
      private_constant :PROLOG_TOKEN, :TAG_BODY, :QNAME

      module_function

      def root_tag(text)
        index = 0
        loop do
          index = skip_space(text, index)
          token = PROLOG_TOKEN.match(text, index)
          break unless token

          index = token.end(0)
        end
        index = skip_space(text, index)
        index < text.length && text[index] == "<" ? tag_at(text, index) : nil
      end

      def skip_space(text, index)
        index += 1 while index < text.length && text[index].match?(/[ \t\r\n]/)
        index
      end

      def tag_at(text, start)
        match = TAG_BODY.match(text, start + 1)
        return nil unless match

        finish = match.end(0) - 1
        tag = text[start..finish]
        qname = tag[QNAME, 1]
        { start: start, finish: finish, tag: tag, qname: qname } if qname
      end

      private_class_method :skip_space, :tag_at
    end
  end
end
