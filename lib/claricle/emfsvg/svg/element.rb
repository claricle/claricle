# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Svg
      # Base value object for an SVG element. Subclasses (Svg::Elements::*)
      # carry typed semantic fields; the base provides a uniform interface
      # for the translation layer's dispatch.
      #
      # Element instances are immutable: built once from a leptris node
      # via the .from_node factory. The node is not retained.
      class Element
        ELEMENT_NAME = "abstract"

        def element_name
          self.class::ELEMENT_NAME
        end

        def children
          []
        end

        # All elements expose `clip_path` (nil by default) so the SharedGdi
        # module can treat every element uniformly. Subclasses with the
        # attribute override via attr_reader.
        def clip_path
          nil
        end

        # Registry: SVG element name -> Element subclass. OCP: register
        # new subclasses via Element.register("rect", Elements::Rect)
        # instead of editing a switch.
        #
        # GLOBAL READ-ONLY: every element class registers while
        # elements.rb loads it, and the last line of that file seals the
        # table -- deep-frozen, so all Ractors read the same one.
        BUILTIN_REGISTRY = {}

        # The Context slot holding the calling Ractor's own registry.
        REGISTRY_KEY = :emfsvg_element_registry
        private_constant :REGISTRY_KEY

        class << self
          # The registry this Ractor dispatches through, and the one
          # +register+ writes to: CONTEXT, because registration mutates it.
          # Seeded from the sealed table, so a worker Ractor that never ran
          # the load-time registrations dispatches all the same.
          def registry
            Claricle.context.fetch(REGISTRY_KEY) { BUILTIN_REGISTRY.dup }
          end

          # Register a subclass for an SVG element name. Before the seal the
          # pair joins the table every Ractor shares; after it, the calling
          # Ractor's own registry.
          def register(element_name, subclass)
            return registry[element_name] = subclass if BUILTIN_REGISTRY.frozen?

            BUILTIN_REGISTRY[element_name] = subclass
          end

          def from_node(node, &source_tag)
            subclass = registry[node.name]
            return subclass.from_node(node, &source_tag) if subclass

            OpenElement.new(name: node.name, children: node.element_children.map do |c|
              from_node(c, &source_tag)
            end)
          end

          # :nodoc:
          # Deep-freezes the builtin table, in place, once every element
          # class has registered. Called by elements.rb.
          def seal_registry
            Ractor.make_shareable(BUILTIN_REGISTRY)
          end
        end
      end

      # Fallback for unknown SVG element types. Carries the element name
      # so handlers can skip it or warn; carries children so traversal
      # still descends into known subtrees.
      class OpenElement < Element
        ELEMENT_NAME = "open"

        attr_reader :name, :children

        def initialize(name:, children: [])
          @name = name
          @children = children.freeze
        end
      end
    end
  end
end
