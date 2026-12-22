# frozen_string_literal: true

module Claricle
  module Emfsvg
    module SpecSupport
      module CanonicalPathConversion
        def convert(path)
          svg = %(<svg xmlns="http://www.w3.org/2000/svg" width="14030" height="9920">#{path}</svg>)
          bytes = Claricle::Emfsvg.from_svg(svg)
          [Eikogram::Emf.parse(bytes).records.map(&:wire), Claricle::Emfsvg.from_bytes(bytes)]
        end
      end
    end
  end
end
