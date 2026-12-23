# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Translation
      # Maps SVG element class -> handler class. Handlers implement
      # `.call(element, context)` which appends records to the context's
      # emitter.
      #
      # OCP: adding a new SVG element type means writing a new handler
      # class and registering it. No existing handler code changes.
      class HandlerRegistry
        # +defaults+ seeds the table, so a registry built from the GLOBAL
        # READ-ONLY +EmfRenderer::DEFAULT_HANDLERS+ starts with every shipped
        # handler -- in whichever Ractor builds it.
        def initialize(defaults = {})
          @handlers = defaults.dup
          @resolved = {}
        end

        def register(element_class, handler)
          @resolved.clear
          @handlers[element_class] = handler
        end

        # Elements of one class share a handler, so each class is resolved
        # (walking its ancestry) once, until the next registration.
        def handler_for(element)
          klass = element.class
          @resolved.fetch(klass) { @resolved[klass] = resolve(klass) }
        end

        def translate(element, context)
          handler = handler_for(element)
          return unless handler

          handler.call(element, context)
        end

        # A handle a constant can hold for a registry that is CONTEXT: the
        # handle itself is frozen and shareable, so every Ractor reads the
        # same object and `equal?` still identifies the default registry,
        # while +object+ builds the registry of the Ractor that asks.
        class PerRactor < Claricle::Context::PerRactor
          def initialize(key, defaults)
            super(key, HandlerRegistry, defaults)
          end

          def register(element_class, handler)
            object.register(element_class, handler)
          end

          def handler_for(element)
            object.handler_for(element)
          end

          def translate(element, context)
            object.translate(element, context)
          end
        end

        private

        def resolve(klass)
          while klass
            return @handlers[klass] if @handlers.key?(klass)

            klass = klass.superclass
          end
          nil
        end
      end
    end
  end
end
