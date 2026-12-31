# frozen_string_literal: true

require "eikogram-ps"

module Claricle
  module Postsvg
    # Base class for every Claricle::Postsvg error. rescue this to catch anything
    # Claricle::Postsvg raises.
    #
    # This is the +eikogram-ps+ base error itself, not a Claricle::Postsvg-owned
    # subclass: the PS-side errors below are raised inside the
    # +eikogram-ps+ gem, so their class is fixed there. A Claricle::Postsvg subclass
    # could never be an ancestor of +Eikogram::Ps::ParseError+, and
    # `rescue Claricle::Postsvg::Error` has to catch parse and render failures.
    Error = Eikogram::Ps::Error

    # ============================================================
    # PS-side errors, owned by the +eikogram-ps+ gem.
    # ============================================================
    #
    # Aliases keep `Claricle::Postsvg::*` rescue clauses working during the
    # transition (deprecated, will be removed at postsvg 1.0). If you
    # maintain postsvg, prefer `Eikogram::Ps::*` in new code.

    # Lexing or parsing failed. Carries +source_position+ when known.
    ParseError = Eikogram::Ps::ParseError
    # Lexer hit a character or construct it could not consume.
    LexError = Eikogram::Ps::LexError
    # Tokens did not form a valid PostScript program (unbalanced braces,
    # missing operands, malformed literal).
    SyntaxError = Eikogram::Ps::SyntaxError
    # PS -> SVG execution failed. Carries +operator_name+ when known.
    RenderError = Eikogram::Ps::RenderError
    # An operator tried to pop more values than the stack held.
    StackUnderflowError = Eikogram::Ps::StackUnderflowError
    # An operator referenced a name that has no definition in any
    # active dictionary.
    UndefinedOperatorError = Eikogram::Ps::UndefinedOperatorError
    # A procedure invocation chain exceeded the depth limit.
    RecursionLimitError = Eikogram::Ps::RecursionLimitError
    # Output exceeded the configured byte limit.
    SizeLimitError = Eikogram::Ps::SizeLimitError
    # Model -> PS source serialization failed.
    SerializeError = Eikogram::Ps::SerializeError
    # Internal control-flow signals used by the visitor to unwind loops
    # and stop program execution. These are NOT user-facing errors — they
    # are caught by the Renderer.
    ExitSignal = Eikogram::Ps::ExitSignal
    QuitSignal = Eikogram::Ps::QuitSignal

    # ============================================================
    # Errors that originate in the SVG side (kept here, not in
    # postscript).
    # ============================================================

    # SVG -> PS translation failed. Carries +element_name+ when known.
    class TranslationError < Error
      attr_reader :element_name

      def initialize(message, element_name: nil)
        @element_name = element_name
        super(message)
      end
    end

    # Encountered an SVG element type with no registered handler.
    class UnsupportedElementError < TranslationError; end

    # A reference (clip-path, gradient, pattern) could not be resolved.
    class UnresolvedReferenceError < TranslationError; end

    # Strict mode: the conversion recorded at least one loss and the caller
    # asked not to accept degraded output. +ledger+ holds the losses that
    # triggered the failure.
    class LossError < Error
      attr_reader :ledger

      def initialize(ledger)
        @ledger = ledger
        super("strict mode: conversion recorded #{ledger.size} " \
              "#{ledger.size == 1 ? 'loss' : 'losses'} " \
              "(#{ledger.summary_text})")
      end
    end

    # Legacy aliases kept so older rescue clauses still match.
    ConversionError = RenderError
    UnsupportedOperatorError = UndefinedOperatorError
  end
end
