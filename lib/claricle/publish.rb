# frozen_string_literal: true

require "digest/sha2"
require "fileutils"
require "json"

module Claricle
  # Publish one figure per output directory, with the receipt shape
  # Vectory::Publish wrote. Targets map to output formats:
  #
  #   html  => svg
  #   print => eps, png
  #
  # Inputs are EMF, PS, EPS and SVG, detected from the file's bytes with
  # Claricle's own detector. Conversions run through Claricle::Image#convert;
  # PNG is rendered from the SVG with Eikogram::Svg::Svg#to_png so fonts
  # and fallback fonts apply, and an EPS target copies an EPS input or
  # converts to EPS through the same hub. A failed conformance check is
  # recorded in the receipt, while conversion errors prevent a receipt from
  # being issued.
  class Publish
    SVG_PROFILE = :base
    PNG_PROFILE = "strict"
    TARGETS = { html: %i[svg].freeze, print: %i[eps png].freeze }.freeze
    INPUTS = %i[emf ps eps svg].freeze
    EPS_UNCHECKED = { "status" => "unchecked",
                      "reason" => "no EPS/PS conformance basis exists (claricle D22)" }.freeze
    PNG_VALIDATORS = %w[eikopixel-png eikopixel/png/services/validation_orchestrator].freeze
    private_constant :EPS_UNCHECKED, :PNG_VALIDATORS

    def self.call(input_path, out_dir:, targets: %i[html print], fonts: {}, fallback_fonts: [])
      new(input_path, out_dir, fonts, fallback_fonts).call(targets)
    end

    def initialize(input_path, out_dir, fonts, fallback_fonts)
      @input = input_path.to_s
      @out_dir = out_dir.to_s
      @receipt_path = File.join(@out_dir, "receipt.json")
      @stem = File.basename(@input, ".*")
      @png_options = { fonts: fonts, fallback_fonts: fallback_fonts, profile: {} }
    end

    def call(targets)
      formats = output_formats(targets)
      @image = Image.from_path(@input)
      raise InvalidFormatError.new(@image.format, INPUTS) unless INPUTS.include?(@image.format)

      load_validators(formats)
      FileUtils.mkdir_p(@out_dir)
      invalidate_receipt
      write_receipt(formats.map { |format| emit(format) })
    end

    private

    def output_formats(targets)
      targets.flat_map do |target|
        TARGETS.fetch(target) { raise InvocationError, "Unknown publish target: #{target}" }
      end.uniq
    end

    # Invalidate before the first overwrite so a later failure cannot leave
    # old hashes or verdicts attached to new bytes.
    def invalidate_receipt
      raise InvocationError, "Receipt would overwrite input: #{@input}" if File.identical?(@input, @receipt_path)

      File.delete(@receipt_path)
    rescue Errno::ENOENT
      nil
    end

    def write_receipt(outputs)
      receipt = { "input" => @input, "outputs" => outputs }
      File.write(@receipt_path, JSON.pretty_generate(receipt))
      receipt
    end

    def load_validators(formats)
      load_validator("eikogram-svg", "eikogram/svg") if formats.intersect?(%i[svg png])
      load_validator("svg_conform", "eikogram/svg/conform") if formats.include?(:svg)
      load_validator("png_conform", *PNG_VALIDATORS) if formats.include?(:png)
    end

    def load_validator(name, *features)
      features.each { |feature| Kernel.require feature }
    rescue LoadError => e
      raise ConformanceUnavailable, "Cannot load #{name} for publishing: #{e.message}"
    end

    def svg_content
      @svg_content ||= @image.format == :svg ? @image.content : @image.convert(to: :svg).content
    end

    def eps_content
      @image.format == :eps ? @image.content : @image.convert(to: :eps).content
    end

    def png_content
      ::Eikogram::Svg::Svg.new(svg_content).to_png(**@png_options).content
    rescue ::Eikogram::Svg::Error => e
      raise ConversionError, "#{e.class}: #{e.message}"
    end

    def convert(format)
      case format
      when :svg then svg_content
      when :eps then eps_content
      when :png then png_content
      end
    end

    def emit(format)
      path = File.join(@out_dir, "#{@stem}.#{format}")
      raise InvocationError, "Output would overwrite input: #{path}" if File.identical?(@input, path)

      File.binwrite(path, convert(format))
      { "path" => path, "format" => format.to_s, "sha256" => Digest::SHA256.file(path).hexdigest,
        "conformance" => check(format, path) }
    end

    def check(format, path)
      case format
      when :svg
        result = ::Eikogram::Svg.validate_file(path, profile: SVG_PROFILE)
        verdict(SVG_PROFILE, ::Eikogram::Svg::VERSION, result)
      when :png
        result = ::Eikopixel::Png::Services::ValidationOrchestrator.validate_file(path, profile: PNG_PROFILE)
        verdict(PNG_PROFILE, ::Eikopixel::Png::VERSION, result)
      when :eps
        EPS_UNCHECKED.dup
      end
    end

    def verdict(profile, version, result)
      { "profile" => profile.to_s, "validator_version" => version,
        "status" => result.valid? ? "pass" : "fail",
        "findings_count" => result.error_count + result.warning_count }
    end
  end
end
