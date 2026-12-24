# frozen_string_literal: true

require_relative "compat"

module Claricle
  # Loads the render stack only when a conversion has passed its local
  # target and input-size checks. Inspection and conformance do not need it.
  module ConversionEngine
    module_function

    def load!
      Compat.require_delegate("eikogram-emf")
      Compat.require_delegate("eikogram-postscript")
      Compat.require_delegate("eikogram-svg")
      Compat.require_delegate_relative("emfsvg", from: __dir__)
      Compat.require_delegate_relative("postsvg", from: __dir__)
      Compat.require_delegate_relative("backends", from: __dir__)

      # The PostScript operator catalogue is autoloaded per category;
      # loading every category once prevents a cold process from failing
      # only when a rendered SVG contains an operator whose category has
      # not been touched yet.
      ::Eikogram::Postscript::Model::Operators.load_all!
    end
  end

  private_constant :ConversionEngine
end
