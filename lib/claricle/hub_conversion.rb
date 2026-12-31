# frozen_string_literal: true

require_relative "errors"
require_relative "detector"
require_relative "models/conversion"
require_relative "native"
require_relative "postscript_procedures"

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
    # therefore reads the hub's `ps` lane. There is no `:eps` hub target, so
    # a gem `:eps` target runs the hub's `ps` projection and then the Ruby
    # PS -> EPS handler, which produces a real EPSF header. That keeps the
    # hub-covered vector formats symmetric in both directions: cgm/pdf/qr
    # can reach EPS exactly as EPS can reach them.
    HUB_SOURCE_ALIASES = { eps: :ps }.freeze
    HUB_TARGET_ALIASES = { eps: :ps }.freeze
    private_constant :HUB_SOURCE_ALIASES, :HUB_TARGET_ALIASES

    module_function

    # Whether `from -> to` is a conversion the native hub lane provides.
    def applicable?(from, to)
      return false if from == to

      targets_for(from).include?(to)
    end

    # The hub's targets for a gem format, as Symbols (empty when the native
    # hub lane is unavailable). A hub `:ps` target also offers the gem's
    # `:eps` target, which {convert} completes through the Ruby PS -> EPS
    # handler.
    def targets_for(format)
      matrix = Native.matrix
      return [] unless matrix

      matrix.fetch(hub_source(format), []).flat_map do |target|
        target == :ps ? [target, :eps] : [target]
      end.uniq
    end

    # Converts `image` to `to` through the native hub. Raises
    # UnsupportedFormat for a pair the hub does not implement and
    # ConversionError when the hub refuses the conversion.
    def convert(image, to:)
      raise UnsupportedFormat.new(image.format, :convert, target: to) unless applicable?(image.format, to)

      hub_to = hub_target(to)
      bytes, meta = hub_call(image, hub_to)
      bytes = eps_from_ps(bytes) if hub_to != to
      build(image, to, bytes, meta)
    rescue Native::CallError => e
      convert_failure(image, to, e)
    end

    def hub_source(format)
      HUB_SOURCE_ALIASES.fetch(format, format)
    end

    def hub_target(format)
      HUB_TARGET_ALIASES.fetch(format, format)
    end

    def hub_call(image, to)
      content = bounded_content(image)
      from = hub_source(image.format)
      content = EpsBinary.postscript_section(content) if from == :ps
      PostscriptProcedures.check!(content) if from == :ps && to == :pdf
      Native.library.convert(content, from: from, to: to)
    end

    # The hub has no EPS writer: project to its PostScript lane, then hand
    # those bytes to the Ruby PS -> EPS handler so the result carries the
    # EPSF header and detects as `:eps`.
    def eps_from_ps(bytes)
      Image.from_content(bytes, format: :ps).convert(to: :eps).content
    rescue ConversionError
      raise
    rescue StandardError => e
      raise ConversionError, "#{e.class}: #{e.message}"
    end

    def convert_failure(image, to, error)
      case error.status
      when Native::STATUS_UNSUPPORTED
        raise UnsupportedFormat.new(image.format, :convert, target: to)
      when Native::STATUS_DECODE
        raise DecodeError, error.message
      when Native::STATUS_PROJECTION
        raise ProjectionError.new(error.message, loss: loss_entries(image, to, error.payload))
      else
        raise ConversionError, error.message
      end
    end

    # The hub can report a PostScript parse failure as a loss, even if it
    # serialized a page. Check both successful and failed PDF projections.
    def loss_entries(image, to, payload)
      entries = payload["loss"] if payload.is_a?(Hash)
      return unless entries.is_a?(Array) && entries.all?(Hash)

      check_parse_loss(entries) if hub_source(image.format) == :ps && to == :pdf
      entries
    end

    def check_parse_loss(entries)
      failure = entries.find { |entry| entry["code"] == "parse" }
      raise DecodeError, failure["detail"] || "PostScript parse error" if failure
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
      entries = loss_entries(image, to, meta)
      Models::Conversion.new(
        source_path: image.path,
        source_format: image.format.to_s,
        target_format: to.to_s,
        lossiness: lossiness(entries, to),
        loss: entries,
        content: bytes
      )
    end

    # A hub `:ps` projection that reports nothing lost is still followed by
    # the Ruby PS -> EPS leg, whose lossiness is unknown, so only an
    # explicit hub loss makes an `:eps` result `lossy`.
    def lossiness(entries, to)
      return "unknown" if entries.nil?
      return "lossy" unless entries.empty?

      to == :eps ? "unknown" : "lossless"
    end

    private_class_method :hub_source, :hub_target, :hub_call, :eps_from_ps,
                         :convert_failure, :loss_entries, :check_parse_loss,
                         :bounded_content, :bounded_read, :build, :lossiness
  end

  private_constant :HubConversion
end
