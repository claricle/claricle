# frozen_string_literal: true

require "bigdecimal"

module Claricle
  module Emfsvg
    # C-printf-compatible float formatting. libemf2svg uses C's printf with
    # the platform's default rounding (round-half-to-even on the actual
    # IEEE-754 double bits). Ruby's Float#round and format("%.4f", v) both
    # lose precision for values landing near the 4-decimal midpoint because
    # they operate on the display value rather than the true bits.
    #
    # Example: 459.04375 stored as 459.04374999… → C: "459.0437",
    # Ruby format: "459.0438". We expose the actual bits via "%.20f"
    # then round via BigDecimal for exact IEEE-754 semantics.
    module FormatHelpers
      module_function

      # Digit strings shared by every formatted number.
      #
      # CONTEXT: one memo per Ractor, filled on first use so a render only
      # pays for the digit groups it actually emits. A constant table would
      # have to keep growing at runtime -- mutable shared state, which no
      # worker Ractor can touch -- and building all 20_000 strings at
      # require costs ~100ms. The domain is bounded (an integer is cached
      # only below INTEGER_CACHE_LIMIT, a fraction is a remainder mod
      # 10_000), so each Ractor's memo stops growing.
      DIGITS_KEY = :emfsvg_format_digits
      INTEGER_CACHE_LIMIT = 10_000
      private_constant :DIGITS_KEY, :INTEGER_CACHE_LIMIT

      # The per-Ractor memo.
      class DigitCache
        def initialize
          @integers = {}
          @fractions = {}
        end

        def integer(value)
          @integers[value] ||= value.to_s.freeze
        end

        def fraction(value)
          @fractions[value] ||= format("%04d", value).freeze
        end
      end
      private_constant :DigitCache

      # Format a single float as "%.4f" with C printf semantics.
      def fmt(n)
        append(+"", n)
      end

      # Append the "%.4f" text of +n+ to +buffer+ and return the buffer.
      # Byte-identical to +fmt+; skips the intermediate string per number.
      def append(buffer, n)
        f = n.to_f
        scaled = f.abs * 10_000.0
        # Fast path: when the scaled value is clearly away from a rounding
        # tie, double rounding error (< 1e-7 below 1e9) cannot change which
        # way it rounds, so plain integer rounding matches the exact
        # half-even result. Ties, zero and huge values take the exact path.
        if f != 0.0 && scaled < 1e9
          floor = scaled.floor
          frac = scaled - floor
          if (frac - 0.5).abs > 1e-6
            units = frac > 0.5 ? floor + 1 : floor
            whole = units / 10_000
            digits = Claricle.context.fetch(DIGITS_KEY) { DigitCache.new }
            buffer << "-" if f.negative?
            buffer << (whole < INTEGER_CACHE_LIMIT ? digits.integer(whole) : whole.to_s)
            buffer << "." << digits.fraction(units % 10_000)
            return buffer
          end
        end

        buffer << fmt_via_decimal(f)
      end

      def fmt_via_decimal(value)
        raise RenderError, "SVG number must be finite" unless value.finite?

        bd = BigDecimal(format("%.20f", value))
        format("%.4f", bd.round(4, half: :even).to_f)
      end

      # Format a coordinate pair as "X,Y " (trailing space, matching
      # libemf2svg's point_draw output).
      def fmt_xy(x, y)
        append_xy(+"", x, y)
      end

      # Append "X,Y " to +buffer+ and return the buffer.
      def append_xy(buffer, x, y)
        append(buffer, x)
        buffer << ","
        append(buffer, y)
        buffer << " "
      end
    end
  end
end
