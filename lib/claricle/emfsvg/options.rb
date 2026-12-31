# frozen_string_literal: true

module Claricle
  module Emfsvg
    # Render options. Frozen on construction; carry through the renderer.
    #
    # `recorder:` takes an {Claricle::Emfsvg::Coverage::Recorder} (or any
    # object with the same `record(wire_class, handled:, output:)` method);
    # nil records nothing.
    Options = Struct.new(:namespace, :width, :height, :verbose, :emf_plus, :font_provider, :recorder, :canonical,
                         keyword_init: true) do
      def initialize(namespace: nil, width: nil, height: nil, verbose: false, emf_plus: false, font_provider: nil,
                     recorder: nil, canonical: false)
        super
        freeze
      end
    end
  end
end
