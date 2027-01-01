# frozen_string_literal: true

module Claricle
  # Converts PNG render options -- the CLI flags, or the same keys in
  # `Claricle.convert(..., png_options: {...})` -- into the keyword
  # arguments `Eikogram::Svg::Svg#to_png` takes: `profile:`, `fonts:` and
  # `fallback_fonts:`. The option names follow the Vectory CLI: `width`,
  # `height`, `scale`, `background`, `font`, `fallback_font` and
  # `font_manifest`.
  #
  # Width and height are whole pixels; scale is the renderer's decimal
  # string; background is "transparent", "#RRGGBB" or "#RRGGBBAA". A font
  # assignment is FAMILY=PATH and may repeat; a fallback assignment is the
  # same. A manifest is the YAML file Eikogram::Svg::FontManifest reads and
  # cannot be combined with explicit fonts.
  class PngOptions
    FONT_NAMES = %w[font fallback_font font_manifest].freeze
    PROFILE_NAMES = %w[width height scale background].freeze
    NAMES = (PROFILE_NAMES + FONT_NAMES).freeze

    class << self
      # The keywords for one convert call, or nil when no PNG option was
      # given. A PNG-only option with any other target is refused here, so
      # a batch fails before it converts or writes anything.
      def build(options, target:)
        return nil if options.nil? || NAMES.none? { |name| given?(options, name) }

        validate_format!(options, target: target)
        new(options).keywords
      end

      # Refuses any option when the target is not PNG. The values are only
      # validated by `keywords`, so a wrong target is reported first.
      def validate_format!(options, target:)
        return if target.to_s == "png"
        return unless NAMES.any? { |name| given?(options, name) }

        raise ConversionError, "Font and render-profile options require PNG output"
      end

      def given?(options, name)
        value = option(options, name)
        !value.nil? && value != []
      end

      def option(options, name)
        return options[name.to_sym] if options.key?(name.to_sym)

        options[name]
      end
    end

    def initialize(options)
      @options = options
    end

    def keywords
      require_manifest_stack
      check_manifest_exclusivity
      { profile: profile, fonts: fonts, fallback_fonts: fallback_fonts }
    end

    private

    def given?(name) = self.class.given?(@options, name)

    def value(name) = self.class.option(@options, name)

    # FontManifest is autoloaded under Eikogram::Svg; the font faces
    # themselves come from svgpng, which eikogram-svg loads lazily.
    def require_manifest_stack
      return unless given?("font_manifest")

      Compat.require_delegate("eikogram/svg")
    rescue LoadError => e
      raise ConversionError, "Cannot load eikogram-svg: #{e.message}"
    end

    def check_manifest_exclusivity
      return unless given?("font_manifest")
      return unless given?("font") || given?("fallback_font")

      raise ConversionError, "--font-manifest cannot be combined with --font or --fallback-font"
    end

    def profile
      PROFILE_NAMES.each_with_object({}) do |name, values|
        next unless given?(name)

        values[name.to_sym] = profile_value(name, value(name))
      end
    end

    def profile_value(name, raw)
      case name
      when "width", "height" then dimension(name, raw)
      when "scale" then scale(raw)
      else raw
      end
    end

    def dimension(name, raw)
      return raw if raw.is_a?(Integer)

      Integer(raw, 10)
    rescue ArgumentError, TypeError
      raise ConversionError, "Invalid PNG #{name}: #{raw}"
    end

    # svgpng requires a decimal string; a Ruby numeric is accepted here and
    # handed over in the form the renderer's profile expects.
    def scale(raw)
      raw.is_a?(Numeric) ? raw.to_s : raw
    end

    def manifest
      @manifest ||= ::Eikogram::Svg::FontManifest.load(value("font_manifest"))
    rescue ::Eikogram::Svg::FontManifestError => e
      raise ConversionError, e.message
    end

    def fonts
      return manifest.fonts if given?("font_manifest")

      Array(value("font")).each_with_object({}) do |assignment, families|
        family, face = font_face(assignment)
        (families[family] ||= []) << face
      end
    end

    def fallback_fonts
      return manifest.fallback_fonts if given?("font_manifest")

      Array(value("fallback_font")).map { |assignment| font_face(assignment).last }
    end

    def font_face(assignment)
      family, path = assignment.split("=", 2)
      if family.nil? || family.strip.empty? || path.nil? || path.empty?
        raise ConversionError, "Font option must be FAMILY=PATH"
      end

      [family, read_face(family, path)]
    end

    def read_face(family, path)
      Compat.require_delegate("svgpng")
      ::Svgpng::FontFace.new(bytes: File.binread(path), source_id: path, family: family)
    rescue LoadError => e
      raise ConversionError, "Cannot load svgpng: #{e.message}"
    rescue ::SystemCallError, IOError => e
      raise ConversionError, "Cannot read font: #{e.message}"
    rescue ::StandardError => e
      raise ConversionError, "Invalid font #{path}: #{e.message}"
    end
  end

  private_constant :PngOptions
end
