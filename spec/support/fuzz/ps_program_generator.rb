# frozen_string_literal: true

module Fuzz
  # Bounded programs with balanced graphics saves, complete paths and finite
  # operands. All choices use a private RNG, independent of RSpec's seed.
  class PsProgramGenerator
    def initialize(seed)
      @random = Random.new(seed)
    end

    def generate(mutation: nil)
      tokens = Array.new(@random.rand(1..4)) { drawing }.join(" ").split
      case mutation
      when :truncate
        tokens = tokens.first(@random.rand(1...tokens.length))
        tokens[-1] = tokens.last[0, @random.rand(0...tokens.last.length)]
      when :corrupt
        tokens[@random.rand(tokens.length)] = choose(["(", "{", "]", "fuzz_unknown", "1e+"])
      when nil
        # Leave the valid program intact.
      else
        raise ArgumentError, "Unknown mutation: #{mutation}"
      end
      "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 300 300\n#{tokens.join(' ')}\n"
    end

    private

    def choose(values)
      values.sample(random: @random)
    end

    def numbers(count, range = -100..100)
      Array.new(count) { @random.rand(range) }.join(" ")
    end

    def drawing
      ["gsave", transform, color, arithmetic,
       "#{@random.rand(1..8)} setlinewidth", "newpath",
       "#{numbers(2)} moveto",
       *Array.new(@random.rand(1..4)) { segment }, "closepath",
       choose(%w[stroke fill eofill]), "grestore"].join(" ")
    end

    def transform
      ["#{numbers(2)} translate", "#{@random.rand(-180..180)} rotate",
       "#{choose([0.5, 1, 2])} #{choose([0.5, 1, 2])} scale"].join(" ")
    end

    def color
      operator, count = choose([["setgray", 1], ["setrgbcolor", 3],
                                ["setcmykcolor", 4], ["sethsbcolor", 3]])
      components = Array.new(count) { @random.rand(0..100) / 100.0 }
      "#{components.join(' ')} #{operator}"
    end

    def arithmetic
      # Keep divisors nonzero and consume the result so paths remain valid.
      "#{@random.rand(-100..100)} #{@random.rand(1..20)} #{choose(%w[add sub mul div idiv mod])} pop"
    end

    def segment
      operator, count = choose([["lineto", 2], ["rlineto", 2],
                                ["curveto", 6], ["rcurveto", 6]])
      "#{numbers(count)} #{operator}"
    end
  end
end
