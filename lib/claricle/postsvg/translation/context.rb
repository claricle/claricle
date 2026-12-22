# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      # Mutable translation context carried through the SVG tree walk.
      # Holds the emitter, the graphics state stack (so handlers can
      # emit gsave/grestore around transforms), the bounding box
      # accumulator, and the scope losses are recorded against.
      class Context
        attr_reader :emitter, :graphics, :bounding_box, :options,
                    :clip_path_registry, :ledger

        def initialize(emitter: RecordEmitter.new,
                       graphics: GraphicsStack.new,
                       bounding_box: BoundingBox.empty,
                       clip_path_registry: ::Claricle::Postsvg::Svg::ClipPathRegistry.empty,
                       options: {}, ledger: Ledger.new)
          @emitter = emitter
          @graphics = graphics
          @bounding_box = bounding_box
          @clip_path_registry = clip_path_registry
          @options = options.freeze
          @ledger = ledger
          @location = Ledger::FILE_LOCATION
          @element_index = 0
        end

        def expand_bbox!(x_range, y_range)
          @bounding_box = @bounding_box.expand(x_range, y_range)
        end

        def eps?
          options.fetch(:eps, false)
        end

        # Records one loss of the SVG -> PS translation. The location is
        # the element being translated when the call is made inside
        # +within_element+, and the whole input file otherwise.
        def record_loss(feature:, kind:, detail:)
          @ledger.record(direction: :svg_to_ps, feature: feature, kind: kind,
                         location: @location, detail: detail)
        end

        # Scopes the losses recorded inside the block to the element being
        # translated. Elements are numbered from 1 in the order the
        # translation visits them, starting at the root element, because
        # the SVG document model carries no source positions.
        def within_element
          outer_location = @location
          @element_index += 1
          @location = "element #{@element_index}"
          yield
        ensure
          @location = outer_location
        end
      end
    end
  end
end
