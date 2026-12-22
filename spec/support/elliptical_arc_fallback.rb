# frozen_string_literal: true

module Claricle
  module Emfsvg
    module SpecSupport
      module EllipticalArcFallback
        module_function

        def flatten(data)
          commands = Claricle::Emfsvg::Svg::PathData::Parser.parse(data)
          Claricle::Emfsvg::Translation::Handlers::PathFlattener.flatten(commands).first
        end
      end
    end
  end
end
