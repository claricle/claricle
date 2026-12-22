# frozen_string_literal: true

module Claricle
  # Loads the render stack only when a conversion has passed its local
  # target and input-size checks. Inspection and conformance do not need it.
  module ConversionEngine
    module_function

    def load!
      require "eikogram-emf"
      require "eikogram-emfsvg"
      require "eikogram-postscript"
      require "eikogram-postsvg"
      require "eikogram-svg"

      # The PostScript operator catalogue is autoloaded per category;
      # loading every category once prevents a cold process from failing
      # only when a rendered SVG contains an operator whose category has
      # not been touched yet.
      ::Eikogram::Postscript::Model::Operators.load_all!
    end
  end

  private_constant :ConversionEngine
end
