# frozen_string_literal: true

require "eikogram-postscript"
require "parslet"
require "thor"
require "leptris"

module Claricle
  # Per-Ractor state, and the record of which state is shared instead: see
  # {Claricle::Context}. This entry point stands alone, so it loads the
  # Context itself -- the transformers below reach their slots on their
  # first call, from any Ractor.
  autoload :Context, "claricle/context"
  const_get(:Context)

  module Postsvg
    autoload :VERSION, "claricle/postsvg/version"

    # ============================================================
    # Posts created and managed by the +eikogram-postscript+ gem.
    # ============================================================
    #
    # `eikogram-postscript` owns PS source parsing, the typed PS domain model,
    # and the PS source serializer. The `Postscript` namespace is the
    # canonical location; the aliases below keep existing user code
    # working during the transition (deprecated, will be removed at
    # postsvg 1.0).
    #
    # If you maintain postsvg, prefer `Eikogram::Postscript::*` in new code.

    Source       = Eikogram::Postscript::Source
    Model        = Eikogram::Postscript::Model
    Serializer   = Eikogram::Postscript::Serializer
    Matrix       = Eikogram::Postscript::Matrix
    Color        = Eikogram::Postscript::Color
    FormatNumber = Eikogram::Postscript::FormatNumber

    # ============================================================
    # Errors.
    # ============================================================
    #
    # `postsvg/errors` owns the whole hierarchy and is the ONLY file that
    # declares a Claricle::Postsvg error: the PS-side names alias their +eikogram-postscript+
    # owners (whose superclass is fixed there), and the SVG-side classes are
    # defined in that file. Declaring any of them in a second place is what
    # made `Claricle::Postsvg::Error` unloadable (`TypeError: superclass mismatch`).
    autoload :Error, "claricle/postsvg/errors"
    autoload :ParseError, "claricle/postsvg/errors"
    autoload :LexError, "claricle/postsvg/errors"
    autoload :SyntaxError, "claricle/postsvg/errors"
    autoload :RenderError, "claricle/postsvg/errors"
    autoload :StackUnderflowError, "claricle/postsvg/errors"
    autoload :UndefinedOperatorError, "claricle/postsvg/errors"
    autoload :RecursionLimitError, "claricle/postsvg/errors"
    autoload :SizeLimitError, "claricle/postsvg/errors"
    autoload :SerializeError, "claricle/postsvg/errors"
    autoload :TranslationError, "claricle/postsvg/errors"
    autoload :UnsupportedElementError, "claricle/postsvg/errors"
    autoload :UnresolvedReferenceError, "claricle/postsvg/errors"
    autoload :LossError, "claricle/postsvg/errors"
    autoload :ConversionError, "claricle/postsvg/errors"
    autoload :UnsupportedOperatorError, "claricle/postsvg/errors"
    autoload :ExitSignal, "claricle/postsvg/errors"
    autoload :QuitSignal, "claricle/postsvg/errors"

    # ============================================================
    # Rendering / SVG-side types owned by postsvg.
    # ============================================================
    autoload :Encodings, "claricle/postsvg/encodings"
    private_constant :Encodings

    autoload :GraphicsContext, "claricle/postsvg/graphics_context"
    autoload :GraphicsStack, "claricle/postsvg/graphics_stack"
    autoload :PathBuilder, "claricle/postsvg/path_builder"
    autoload :SvgBuilder, "claricle/postsvg/svg_builder"
    autoload :Options, "claricle/postsvg/options"
    autoload :FontMetrics, "claricle/postsvg/font_metrics"
    autoload :Ledger, "claricle/postsvg/ledger"
    autoload :Renderer, "claricle/postsvg/renderer"
    autoload :Visitors, "claricle/postsvg/visitors"
    autoload :Svg, "claricle/postsvg/svg"
    autoload :Translation, "claricle/postsvg/translation"
    autoload :CLI, "claricle/postsvg/cli"

    # Legacy implementations retained on disk for reference. Not on the
    # public autoload path; require explicitly if needed:
    #   require "claricle/postsvg/tokenizer"
    #   require "claricle/postsvg/interpreter"
    #   require "claricle/postsvg/parser"
    #   require "claricle/postsvg/converter"
    #   require "claricle/postsvg/svg_generator"
    #   require "claricle/postsvg/graphics_state"
    #   require "claricle/postsvg/colors"

    # The %%Creator every PS/EPS this gem writes carries. The serializer's
    # own default names its version ("Eikogram::Postscript 0.2.2"), so the
    # same SVG gave different bytes whenever eikogram-postscript moved; the
    # name alone keeps the output canonical. The header carries no
    # %%CreationDate at all, so SOURCE_DATE_EPOCH has nothing to set.
    # A caller's own +creator:+ still wins.
    CREATOR = "Eikogram::Postscript"

    class << self
      # PS/EPS source -> SVG string. With +strict: true+ the conversion
      # raises Claricle::Postsvg::LossError instead of returning lossy output.
      def to_svg(source, **options)
        svg, ledger = to_svg_with_ledger(source, **options)
        enforce_strict(ledger, options)
        svg
      end

      # PS/EPS source -> SVG string and the ledger of every loss the
      # conversion recorded. +strict:+ is accepted and ignored here: the
      # ledger is returned for the caller to inspect.
      def to_svg_with_ledger(source, **options)
        program = Eikogram::Postscript::Source.parse(source)
        Renderer.call_with_ledger(program, Options.new(**conversion_options(options)))
      end

      # PS/EPS file -> SVG string. Writes to +output_path+ if given;
      # returns the SVG string either way.
      def to_svg_file(input_path, output_path = nil, **options)
        svg = to_svg(File.read(input_path), **options)
        File.write(output_path, svg) if output_path
        svg
      end

      # SVG string -> PS source. Pass +eps: true+ for EPS output and
      # +strict: true+ to raise Claricle::Postsvg::LossError on any loss.
      def to_ps(svg_string, eps: false, **options)
        ps, ledger = to_ps_with_ledger(svg_string, eps: eps, **options)
        enforce_strict(ledger, options)
        ps
      end

      # SVG string -> PS source and the ledger of every loss the
      # translation recorded. +strict:+ is accepted and ignored here: the
      # ledger is returned for the caller to inspect.
      def to_ps_with_ledger(svg_string, eps: false, **options)
        document = Svg::Parser.call(svg_string)
        program, ledger = Translation::PsRenderer.call_with_ledger(document, eps: eps)
        serializer_options = { creator: CREATOR }.merge(conversion_options(options))
        [Serializer.call(program, eps: eps, **serializer_options), ledger]
      end

      # SVG string -> EPS source.
      def to_eps(svg_string, **options)
        to_ps(svg_string, eps: true, **options)
      end

      # SVG string -> EPS source and the ledger of recorded losses.
      def to_eps_with_ledger(svg_string, **options)
        to_ps_with_ledger(svg_string, eps: true, **options)
      end

      # SVG file -> PS source. Writes to +output_path+ if given.
      def to_ps_file(input_path, output_path = nil, eps: false, **options)
        ps = to_ps(File.read(input_path), eps: eps, **options)
        File.write(output_path, ps) if output_path
        ps
      end

      # Backwards-compatible aliases. Pre-0.2 the only direction was
      # PS -> SVG; existing callers used +convert+ / +convert_file+.
      alias convert to_svg
      alias convert_file to_svg_file
      alias convert_with_ledger to_svg_with_ledger

      private

      # +strict+ is a policy about the result, not a conversion parameter,
      # so it never reaches Options or the Serializer.
      def conversion_options(options)
        options.except(:strict)
      end

      def enforce_strict(ledger, options)
        return unless options[:strict]
        return if ledger.empty?

        raise LossError, ledger
      end
    end
  end
end
