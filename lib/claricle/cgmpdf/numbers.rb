# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Keep whole PDF numbers as integers and limit fractions to four decimals
    # so the output does not depend on how a Rational coordinate expands.
    module Numbers
      def self.round(value)
        rounded = value.to_f.round(4)
        rounded == rounded.to_i ? rounded.to_i : rounded
      end
    end
  end
end
