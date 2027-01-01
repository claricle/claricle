# frozen_string_literal: true

module Claricle
  # Renders a vector image to PNG through Eikogram::Svg's renderer. This is
  # the path taken when PNG render options are given: the native hub PNG
  # lane has no options of its own. A source that is not already SVG is
  # converted to SVG first through the ordinary conversion path, so the
  # rendered PNG follows the same source -> SVG leg.
  #
  # Lossiness is composed from the legs that ran. A clean SVG -> PNG render
  # reports `lossless` with an empty loss list (the renderer reported no
  # font substitutions); each font substitution becomes a `lossy` entry
  # with code `font_substitution` and its detail. A converted source keeps
  # its own lossiness, raised to the worse of the two legs (lossy > unknown
  # > lossless), and a `nil` loss report from the conversion stays `nil`
  # unless the render added entries.
  module PngRender
    LEVELS = { "lossless" => 0, "unknown" => 1, "lossy" => 2 }.freeze
    FONT_SUBSTITUTION = "font_substitution"
    private_constant :LEVELS, :FONT_SUBSTITUTION

    module_function

    def render(image, keywords)
      Compat.require_delegate("eikogram/svg")
      source = svg_source(image)
      png = render_png(source[:bytes], keywords)
      conversion(image, source[:conversion], png)
    rescue ::Eikogram::Svg::Error => e
      raise ConversionError, "#{e.class}: #{e.message}"
    end

    def svg_source(image)
      return { bytes: image.content, conversion: nil } if image.format == :svg

      conversion = image.convert(to: :svg)
      { bytes: conversion.content, conversion: conversion }
    end

    def render_png(bytes, keywords)
      ::Eikogram::Svg::Svg.new(bytes).to_png(**keywords)
    end

    def conversion(image, base, png)
      entries = warning_entries(png.warnings)
      Models::Conversion.new(
        source_path: image.path, source_format: image.format.to_s,
        target_format: "png", lossiness: lossiness(base, entries),
        loss: loss(base, entries), content: png.content
      )
    end

    def warning_entries(warnings)
      warnings.map do |warning|
        { "code" => FONT_SUBSTITUTION, "detail" => warning_detail(warning) }
      end.uniq
    end

    def warning_detail(warning)
      scalars = warning.scalars.map { |scalar| format("U+%04X", scalar) }.join(",")
      "#{warning.requested_family} -> #{warning.selected_family}; style=#{warning.style}; " \
        "weight=#{warning.weight}; stretch=#{warning.stretch}; scalars=#{scalars}"
    end

    def lossiness(base, entries)
      rendered = entries.empty? ? "lossless" : "lossy"
      return rendered unless base

      LEVELS.fetch(base.lossiness) >= LEVELS.fetch(rendered) ? base.lossiness : rendered
    end

    def loss(base, entries)
      return entries if base.nil?
      return base.loss if entries.empty?

      base.loss.nil? ? entries : base.loss + entries
    end

    private_class_method :svg_source, :render_png, :conversion, :warning_entries,
                         :warning_detail, :lossiness, :loss
  end

  private_constant :PngRender
end
