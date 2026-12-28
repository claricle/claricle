# frozen_string_literal: true

require "strscan"
require_relative "errors"

module Claricle
  # Procedure braces delimit source, even in a program that draws no pages.
  # Scan only those delimiters, without building a second token stream for
  # the whole document. Brackets and dictionary markers are executable names.
  module PostscriptProcedures
    def self.check!(source)
      scanner = StringScanner.new(source)
      depth = 0
      while (brace = next_brace(scanner))
        depth += brace == "{" ? 1 : -1
        raise DecodeError, "stray PostScript '}' at byte #{scanner.pos - 1}" if depth.negative?
      end
      raise DecodeError, "unterminated PostScript procedure '{'" if depth.positive?
    end

    def self.next_brace(scanner)
      while scanner.skip_until(/[%({}]|<~/)
        case scanner.matched
        when "%" then scanner.skip(/[^\r\n]*/)
        when "(" then skip_string(scanner)
        when "<~" then scanner.skip_until(/~>/) || scanner.terminate
        else return scanner.matched
        end
      end
    end
    private_class_method :next_brace

    # Parentheses nest in literal strings. A backslash quotes the next
    # byte, including another backslash. The decoder handles lexical errors.
    def self.skip_string(scanner)
      depth = 1
      while depth.positive? && scanner.skip_until(/[()\\]/)
        case scanner.matched
        when "\\" then scanner.get_byte
        when "(" then depth += 1
        when ")" then depth -= 1
        end
      end
      scanner.terminate if depth.positive?
    end
    private_class_method :skip_string
  end
  private_constant :PostscriptProcedures
end
