# frozen_string_literal: true

require "eikogram-emf"

module Claricle
  # Per-Ractor state, and the record of which state is shared instead: see
  # {Claricle::Context}. This entry point stands alone, so it loads the
  # Context itself -- the transformers below reach their slots on their
  # first call, from any Ractor.
  autoload :Context, "claricle/context"
  const_get(:Context)

  module Emfsvg
    autoload :VERSION, "claricle/emfsvg/version"
    autoload :Error, "claricle/emfsvg/error"
    autoload :FormatError, "claricle/emfsvg/error"
    autoload :ParseError, "claricle/emfsvg/error"
    autoload :RenderError, "claricle/emfsvg/error"
    autoload :ResourceLimitError, "claricle/emfsvg/error"
    autoload :Renderer, "claricle/emfsvg/renderer"
    autoload :DeviceContext, "claricle/emfsvg/device_context"
    autoload :ObjectTable, "claricle/emfsvg/object_table"
    autoload :TransformStack, "claricle/emfsvg/transform_stack"
    autoload :SvgBuilder, "claricle/emfsvg/svg_builder"
    autoload :Options, "claricle/emfsvg/options"
    autoload :DibDecoder, "claricle/emfsvg/dib_decoder"
    autoload :PngEncoder, "claricle/emfsvg/png_encoder"
    autoload :ClipRegion, "claricle/emfsvg/clip_region"
    autoload :BsdRand, "claricle/emfsvg/bsd_rand"
    autoload :FormatHelpers, "claricle/emfsvg/format_helpers"
    autoload :GlyphIndexMapper, "claricle/emfsvg/glyph_index_mapper"
    autoload :PngDecoder, "claricle/emfsvg/png_decoder"
    autoload :DibEncoder, "claricle/emfsvg/dib_encoder"
    autoload :Svg, "claricle/emfsvg/svg"
    autoload :Translation, "claricle/emfsvg/translation"
    autoload :DrawingHint, "claricle/emfsvg/drawing_hint"
    autoload :RecordAccess, "claricle/emfsvg/record_access"
    autoload :Native, "claricle/emfsvg/native"
    autoload :Runtime, "claricle/emfsvg/runtime"
    autoload :RuntimeSteps, "claricle/emfsvg/runtime_steps"
    autoload :Coverage, "claricle/emfsvg/coverage"
    autoload :Canonical, "claricle/emfsvg/canonical"
    autoload :Visitors, "claricle/emfsvg/visitors"

    const_get(:Error)

    class << self
      # The context of the calling Ractor: where CONTEXT state lives. Global
      # read-only content -- the shipped element and handler tables, the
      # encoding/colour tables, the record catalogues -- is shared with every
      # Ractor through Ractor.make_shareable, not stored here. See
      # {Claricle::Context}.
      def context
        Claricle.context
      end

      # Whether the caller runs in the main Ractor. Ractor.main? arrived in
      # Ruby 3.4; Ractor.main is the 3.3-compatible spelling.
      def main_ractor?
        Ractor.current == Ractor.main
      end

      # Render an Eikogram::Emf::Model::Metafile to an SVG string.
      #
      # Options:
      #   namespace:  XML namespace prefix, e.g. "svg" (default: none)
      #   width:      override viewport width (default: from metafile header)
      #   height:     override viewport height
      #   verbose:    print record-by-record dispatch to STDERR (default: false)
      #   canonical:  normalize the finished SVG with Canonical.call (default: false)
      #   emf_plus:   attempt to render EMF+ records instead of EMF fallback
      #               (default: false — EMF+ is structured-parsed by emf but
      #               not yet rendered)
      def to_svg(metafile, **options)
        requested = Options.new(**options)
        svg = Renderer.call(metafile, requested)
        warn_skipped_records(metafile)
        requested.canonical ? Canonical.call(svg) : svg
      rescue Eikogram::Emf::Error => e
        reraise_upstream_error(e)
      end

      # Parse from bytes then render.
      def from_bytes(bytes, **options)
        check_input_size!(bytes.bytesize)
        to_svg(parse_metafile(bytes), **options)
      end

      # Parse from a file path then render.
      def from_file(path, **options)
        check_input_size!(File.size(path))
        from_bytes(File.binread(path), **options)
      end

      # Translate an Svg::Document to EMF bytes.
      def to_emf(document)
        metafile = Translation::EmfRenderer.call(document)
        Eikogram::Emf.serialize(metafile)
      end

      # Parse SVG string and translate to EMF bytes.
      def from_svg(svg_string)
        to_emf(Svg::Parser.call(svg_string))
      end

      # Parse SVG from a file path and translate to EMF bytes.
      def from_svg_file(path)
        from_svg(File.read(path))
      end

      private

      def warn_skipped_records(metafile)
        return unless metafile.respond_to?(:diagnostics)

        skipped = metafile.diagnostics.select { |diagnostic| diagnostic.disposition == :skipped }
        return if skipped.empty?

        entries = skipped.sort_by(&:record_index).map do |diagnostic|
          "index=#{diagnostic.record_index},type=#{diagnostic.record_type}," \
            "code=#{diagnostic.record_code},offset=#{diagnostic.byte_offset}"
        end
        Kernel.warn("emfsvg: skipped EMF records: #{entries.join(';')}")
      end

      def reraise_upstream_error(error)
        raise error unless defined?(Eikogram::Emf::ResourceLimitError) && error.is_a?(Eikogram::Emf::ResourceLimitError)

        raise ResourceLimitError.new(resource: error.resource, limit: error.limit, actual: error.actual), cause: error
      end

      def check_input_size!(actual)
        limit = Eikogram::Emf::Emr::Parser::MAX_INPUT_BYTES
        return if actual <= limit

        raise ResourceLimitError.new(resource: :input_bytes, limit: limit, actual: actual)
      end

      def parse_metafile(bytes)
        Eikogram::Emf.parse(bytes)
      rescue Eikogram::Emf::FormatError, Eikogram::Emf::ParseError => e
        raise ParseError, e.message, cause: e
      rescue Eikogram::Emf::Error => e
        reraise_upstream_error(e)
      end
    end
  end
end
