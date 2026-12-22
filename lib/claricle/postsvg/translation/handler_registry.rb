# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      # Maps SVG element class -> handler class. Handlers implement
      # +.call(element, context)+ which appends Model records to the
      # context's emitter.
      #
      # OCP: adding a new SVG element type means writing a new handler
      # class and registering it. No existing handler code changes.
      class HandlerRegistry
        # Presentation attributes that this translation cannot represent in
        # PostScript. An attribute is recorded once per element carrying it,
        # whether the handler reads it or not.
        DROPPED_ATTRIBUTES = {
          "clip-path" => "clipping is not applied; the PostScript output " \
                         "paints without the clip path",
          "fill-opacity" => "transparency has no PostScript representation; " \
                            "painted fully opaque",
          "filter" => "SVG filters have no PostScript representation; the " \
                      "element is painted unfiltered",
          "mask" => "SVG masks have no PostScript representation; the " \
                    "element is painted unmasked",
          "opacity" => "transparency has no PostScript representation; " \
                       "painted fully opaque",
          "stroke-opacity" => "transparency has no PostScript representation; " \
                              "painted fully opaque",
        }.freeze

        def initialize
          @handlers = {}
        end

        def register(element_class, handler)
          @handlers[element_class] = handler
        end

        def handler_for(element)
          klass = element.class
          while klass
            return @handlers[klass] if @handlers.key?(klass)

            klass = klass.superclass
          end
          nil
        end

        def translate(element, context)
          context.within_element do
            handler = handler_for(element)
            record_unsupported_element(element, handler, context)
            record_dropped_attributes(element, context)
            handler&.call(element, context)
          end
        end

        private

        def record_unsupported_element(element, handler, context)
          return unless handler.nil? || handler == Handlers::OpenHandler

          name = element.is_a?(Svg::OpenElement) ? element.name : element.element_name
          context.record_loss(feature: name, kind: :dropped,
                              detail: "unsupported SVG element")
        end

        def record_dropped_attributes(element, context)
          DROPPED_ATTRIBUTES.each do |name, detail|
            next unless element.attributes.key?(name)

            context.record_loss(feature: name, kind: :dropped, detail: detail)
          end
        end
      end
    end
  end
end
