# frozen_string_literal: true

module Claricle
  module Emfsvg
    module SpecSupport
      module UnusedClipDefinitionHelpers
        def convert(body)
          bytes = Claricle::Emfsvg.from_svg(%(<svg width="40" height="40">#{body}</svg>))
          [Claricle::Emfsvg.from_bytes(bytes), Eikogram::Emf.parse(bytes).records.map(&:wire)]
        end
      end
    end
  end
end
