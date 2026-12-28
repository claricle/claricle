# frozen_string_literal: true

require "strscan"

require_relative "errors"
require_relative "models/conversion"
require_relative "native"

module Claricle
  # The native conversion lane: every hub-supported pair the existing Ruby
  # handlers do not already cover runs through {Claricle::Native}
  # (claricle-ffi's `claricle_v1_*` hub family, claricle/claricle#146).
  #
  # The hub's LossReport maps onto the gem's lossiness vocabulary: an empty
  # report is a positive "lossless" claim, any recorded entry is "lossy",
  # and a body without a readable report stays "unknown".
  module HubConversion
    # Matches the other converters' read bound.
    MAX_BYTES = 200 * 1024 * 1024
    private_constant :MAX_BYTES

    # The hub has one PostScript format (`ps`) for both PostScript programs
    # and EPS; the gem names them `:ps` and `:eps`. A hub SOURCE of `:eps`
    # therefore reads the hub's `ps` lane. There is no `:eps` hub target.
    HUB_SOURCE_ALIASES = { eps: :ps }.freeze
    private_constant :HUB_SOURCE_ALIASES

    module_function

    # Whether `from -> to` is a conversion the native hub lane provides.
    def applicable?(from, to)
      return false if from == to

      targets_for(from).include?(to)
    end

    # The hub's targets for a gem format, as Symbols (empty when the native
    # hub lane is unavailable).
    def targets_for(format)
      matrix = Native.matrix
      return [] unless matrix

      matrix.fetch(hub_source(format), []).dup
    end

    # Converts `image` to `to` through the native hub. Raises
    # UnsupportedFormat for a pair the hub does not implement and
    # ConversionError when the hub refuses the conversion.
    def convert(image, to:)
      raise UnsupportedFormat.new(image.format, :convert, target: to) unless applicable?(image.format, to)

      bytes, meta = hub_call(image, to)
      build(image, to, bytes, meta)
    rescue Native::CallError => e
      convert_failure(image, to, e)
    end

    def hub_source(format)
      HUB_SOURCE_ALIASES.fetch(format, format)
    end

    # The hub can finish a page before an unmatched delimiter. Check the
    # program whether that page was serialized or projection failed.
    def hub_call(image, to)
      content = bounded_content(image)
      from = hub_source(image.format)
      content = EpsBinary.postscript_section(content) if from == :ps
      postscript_pdf = from == :ps && to == :pdf
      result = Native.library.convert(content, from: from, to: to)
      check_postscript(content, result.last) if postscript_pdf
      result
    rescue Native::CallError => e
      check_postscript(content, e.payload) if postscript_pdf && e.status == Native::STATUS_PROJECTION
      raise
    end

    def check_postscript(content, meta)
      failure = loss_entries(meta)&.find { |entry| entry["code"] == "parse" }
      raise DecodeError, failure["detail"] || "PostScript parse error" if failure

      check_delimiters(content)
    end

    def loss_entries(payload)
      entries = payload["loss"] if payload.is_a?(Hash)
      entries if entries.is_a?(Array) && entries.all?(Hash)
    end

    # The hub accepts a stray closing brace at top level and can finish a
    # page before an unterminated procedure. One linear pass over the
    # delimiters -- skipping comments, strings, hex and base-85 strings --
    # decides that, so the verdict never depends on a time bound.
    #
    # The pass stops at an executable `currentfile`: what follows is data
    # the program reads itself (inline image or filter data), which is
    # not PostScript syntax. Only the hub can judge the rest, so the
    # native outcome stands for it.
    def check_delimiters(content)
      scanner = StringScanner.new(content.b)
      depth = 0
      until scanner.eos?
        if (run = scanner.scan(/[^%(){}<>]+/))
          return if run.match?(CURRENTFILE)

          next
        end
        depth = check_delimiter(scanner, scanner.getch, depth)
      end
      raise DecodeError, "unterminated PostScript procedure" unless depth.zero?
    end

    # `currentfile` as an executable name: not `/currentfile`, not part of
    # a longer name. Runs are already split at `(){}<>%`.
    CURRENTFILE = %r{(?:\A|[\s\[\]\0])currentfile(?=\z|[\s\[\]/\0])}
    private_constant :CURRENTFILE

    def check_delimiter(scanner, char, depth)
      return depth + 1 if char == "{"
      return close_procedure(depth) if char == "}"

      skip_token(scanner, char)
      depth
    end

    def close_procedure(depth)
      raise DecodeError, "unmatched PostScript closing brace" if depth.zero?

      depth - 1
    end

    def skip_token(scanner, char)
      case char
      when "%" then scanner.skip(/[^\r\n]*/)
      when "(" then skip_string(scanner)
      when "<" then skip_angle(scanner)
      when ">" then raise DecodeError, "unmatched PostScript `>`" unless scanner.skip(/>/)
      when ")" then raise DecodeError, "unmatched PostScript `)`"
      end
    end

    def skip_string(scanner)
      nesting = 1
      until nesting.zero?
        scanner.skip(/[^()\\]+/)
        case scanner.getch
        when nil then raise DecodeError, "unterminated PostScript string"
        when "\\" then scanner.getch
        when "(" then nesting += 1
        when ")" then nesting -= 1
        end
      end
    end

    def skip_angle(scanner)
      return if scanner.skip(/</)

      if scanner.skip(/~/)
        raise DecodeError, "unterminated PostScript base-85 string" unless scanner.skip_until(/~>/)
      else
        raise DecodeError, "malformed PostScript hex string" unless scanner.skip(/[0-9A-Fa-f\s\0]*>/)
      end
    end

    def convert_failure(image, to, error)
      case error.status
      when Native::STATUS_UNSUPPORTED
        raise UnsupportedFormat.new(image.format, :convert, target: to)
      when Native::STATUS_DECODE
        raise DecodeError, error.message
      when Native::STATUS_PROJECTION
        raise ProjectionError.new(error.message, loss: loss_entries(error.payload) || [])
      else
        raise ConversionError, error.message
      end
    end

    # Bounds the READ itself, the same way the Ruby handlers do: the hub
    # conversion needs the whole input in memory for the FFI call.
    def bounded_content(image)
      content = image.with_source { |source| bounded_read(source, MAX_BYTES + 1) }
      return content if content.bytesize <= MAX_BYTES

      raise ConversionError, "#{image.format} image exceeds the #{MAX_BYTES}-byte convert limit"
    end

    def bounded_read(source, length)
      return source.read(length) || "".b if source.respond_to?(:read)

      source.byteslice(0, length)
    end

    def build(image, to, bytes, meta)
      entries = loss_entries(meta)
      Models::Conversion.new(
        source_path: image.path,
        source_format: image.format.to_s,
        target_format: to.to_s,
        lossiness: lossiness(entries),
        loss: entries || [],
        content: bytes
      )
    end

    def lossiness(entries)
      return "unknown" unless entries.is_a?(Array)

      entries.empty? ? "lossless" : "lossy"
    end

    private_class_method :hub_source, :hub_call, :convert_failure,
                         :check_postscript, :loss_entries, :check_delimiters,
                         :check_delimiter, :close_procedure, :skip_token,
                         :skip_string, :skip_angle,
                         :bounded_content, :bounded_read, :build, :lossiness
  end

  private_constant :HubConversion
end
