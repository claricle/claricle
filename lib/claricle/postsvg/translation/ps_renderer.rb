# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      # Top-level orchestrator: takes an Svg::Document, walks its element
      # tree via a HandlerRegistry, and produces a Model::Program whose
      # body the Serializer consumes.
      class PsRenderer
        # GLOBAL READ-ONLY: the SVG element classes this renderer translates
        # and the handler for each. Built once here, deep-frozen, shared with
        # every Ractor; each Ractor's default registry is seeded from it.
        DEFAULT_HANDLERS = Ractor.make_shareable(
          {
            Svg::Elements::Svg => Handlers::SvgHandler,
            Svg::Elements::Group => Handlers::GroupHandler,
            Svg::Elements::Path => Handlers::PathHandler,
            Svg::Elements::Rect => Handlers::RectHandler,
            Svg::Elements::Circle => Handlers::CircleHandler,
            Svg::Elements::Ellipse => Handlers::EllipseHandler,
            Svg::Elements::Line => Handlers::LineHandler,
            Svg::Elements::Polyline => Handlers::PolylineHandler,
            Svg::Elements::Polygon => Handlers::PolygonHandler,
            Svg::Elements::Text => Handlers::TextHandler,
            Svg::Elements::Image => Handlers::ImageHandler,
            Svg::Elements::Defs => Handlers::DefsHandler,
            Svg::Elements::ClipPath => Handlers::ClipPathHandler,
            Svg::OpenElement => Handlers::OpenHandler,
          },
        )

        # Child handlers recurse through this registry, bypassing the
        # renderer's root dispatch. Keep counts on the translation context
        # so concurrent conversions never share them.
        class CountingRegistry < HandlerRegistry
          def translate(element, context)
            counts = context.options[:element_counts]
            counts[element.class.name] += 1 if counts
            super
          end
        end
        private_constant :CountingRegistry

        # The default registry. The handle is GLOBAL READ-ONLY -- frozen and
        # shareable, so any Ractor can read the constant -- while the
        # registry it dispatches to is CONTEXT, built and registered in the
        # Ractor that first dispatches (see HandlerRegistry::PerRactor).
        DEFAULT_REGISTRY = HandlerRegistry::PerRactor.new(
          :postsvg_translation_registry, DEFAULT_HANDLERS, CountingRegistry
        )

        class << self
          # Whether this Ractor's default registry has its handlers. CONTEXT,
          # like the registry it describes: true in a Ractor that has
          # dispatched through it, false in one that has not.
          #
          # The name stays as it was when this was an +attr_reader+: it is the
          # documented accessor callers already read.
          # rubocop:disable-next Naming/PredicateMethod
          def default_registered
            DEFAULT_REGISTRY.built?
          end

          # Idempotent, and per Ractor: the shipped pairs are what
          # +DEFAULT_HANDLERS+ seeds, so this only builds the registry of the
          # Ractor that calls it. Called automatically by +default_registry+
          # before each translate, so callers don't need to remember to
          # invoke it.
          def register_default_handlers!
            DEFAULT_REGISTRY.build!
          end

          # Public accessor: returns the default registry after ensuring
          # handlers are registered. Use this in handlers instead of
          # reaching for the constant directly.
          def default_registry
            register_default_handlers!
            DEFAULT_REGISTRY
          end
        end

        def self.call(document, eps: false, registry: nil)
          registry ||= default_registry
          new(document, eps: eps, registry: registry).call
        end

        # @api private
        def self.call_with_ledger(document, eps: false, registry: nil)
          ledger = Ledger.new
          renderer = new(document, eps: eps, registry: registry || default_registry)
          [renderer.call(ledger: ledger), ledger]
        end

        attr_reader :document, :eps, :registry

        def initialize(document, eps:, registry:)
          @document = document
          @eps = eps
          @registry = registry
        end

        def call(ledger: Ledger.new, element_counts: nil)
          emitter = RecordEmitter.new
          bbox = compute_viewport_bbox
          options = { eps: eps }
          options[:element_counts] = element_counts if element_counts
          context = Context.new(emitter: emitter,
                                bounding_box: bbox,
                                clip_path_registry: document.clip_paths,
                                options: options, ledger: ledger)
          dispatch(document.root_element, context)
          build_program(emitter, context)
        end

        private

        def compute_viewport_bbox
          if document.viewbox
            x, y, width, height = document.viewbox
            BoundingBox.new(min_x: x, min_y: y, max_x: x + width,
                            max_y: y + height)
          elsif document.width && document.height
            BoundingBox.new(min_x: 0, min_y: 0, max_x: document.width,
                            max_y: document.height)
          else
            BoundingBox.empty
          end
        end

        def dispatch(element, context)
          registry.translate(element, context)
        end

        # SVG's y axis points down; PostScript's points up. Convert once at
        # the document boundary, before any authored element transforms.
        def coordinate_conversion(bbox)
          emitter = RecordEmitter.new
          emitter.emit(Model::Operators::Transformations::Translate.new(
                         tx: 0, ty: bbox[3] - bbox[1],
                       ))
          emitter.emit(Model::Operators::Transformations::Scale.new(sx: 1, sy: -1))
          emitter.records
        end

        def build_program(emitter, context)
          bbox = context.bounding_box
          header_bbox =
            if bbox.empty?
              record_default_page_size(context)
              [0, 0, 595, 842] # A4 fallback
            else
              bbox.to_a
            end
          header = Model::Program::Header.new(
            bounding_box: header_bbox,
            epsf: eps,
            title: "Translated by Claricle::Postsvg #{::Claricle::Postsvg::VERSION}",
          )
          Model::Program.new(header: header,
                             body: coordinate_conversion(header_bbox) + emitter.records)
        end

        # No viewport and no painted geometry leave nothing to put in the
        # header, so the page size is an assumption rather than a
        # measurement.
        def record_default_page_size(context)
          context.record_loss(feature: "bounding box", kind: :approximated,
                              detail: "no viewBox, width or height and no " \
                                      "painted geometry; using the default A4 " \
                                      "page size")
        end
      end
    end
  end
end
