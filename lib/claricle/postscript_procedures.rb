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
        when "%" then skip_comment(scanner)
        when "(" then skip_string(scanner)
        when "<~" then scanner.skip_until(/~>/) || scanner.terminate
        else return scanner.matched
        end
      end
    end
    private_class_method :next_brace

    # The scanner has consumed the first % of the comment. Only a DSC
    # declaration at the start of a line can introduce opaque data.
    LINE_END = /\r\n?|\n/
    BINARY = /%BeginBinary:[ \t]*(\d+)[ \t]*#{LINE_END}/
    DATA = /%BeginData:[ \t]*(\d+)(?:[ \t]+(?:ASCII|Binary|Hex))?(?:[ \t]+(Bytes|Lines))?[ \t]*#{LINE_END}/

    def self.skip_comment(scanner)
      start = scanner.pos - 1
      at_margin = start.zero? || [10, 13].include?(scanner.string.getbyte(start - 1))
      if at_margin && (scanner.skip(BINARY) || scanner.skip(DATA))
        skip_payload(scanner, scanner[1].to_i, scanner[2])
      else
        # Form feed ends a PostScript comment without ending a DSC data line.
        scanner.skip(/[^\r\n\f]*/)
      end
    end
    private_class_method :skip_comment

    # Count from the declaration's line ending. The payload itself can
    # contain an apparent %%EndData or %%EndBinary comment.
    def self.skip_payload(scanner, count, unit)
      if unit == "Lines"
        count.times { return scanner.terminate unless scanner.skip_until(LINE_END) }
      else
        scanner.pos += [count, scanner.rest_size].min
      end
    end
    private_class_method :skip_payload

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
