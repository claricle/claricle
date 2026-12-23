# frozen_string_literal: true

module Claricle
  module Emfsvg
    module Svg
      module Elements
        # Common presentation attribute parsing shared by every shape.
        # Module function — call as `Stylable.parse_style(node)` from
        # an Element subclass's `.from_node` factory.
        #
        # Paint and Stroke are immutable value objects, and a drawing repeats
        # a handful of distinct fill/stroke combinations across thousands of
        # elements, so one instance per distinct attribute set is shared
        # instead of parsing and allocating the same objects for every
        # element.
        module Stylable
          # Distinct attribute sets remembered; past this, parsing falls back
          # to building a fresh pair, so a hostile document cannot grow it.
          PAINT_CACHE_LIMIT = 1024

          # The Context slot holding the calling Ractor's cache.
          PAINT_CACHE_KEY = :emfsvg_paint_cache
          private_constant :PAINT_CACHE_KEY, :PAINT_CACHE_LIMIT

          module_function

          def parse_style(node)
            fill, stroke = paints(
              node["fill"], node["stroke"], node["stroke-width"],
              node["stroke-dasharray"], node["stroke-linecap"], node["stroke-linejoin"],
              node["stroke-miterlimit"]
            )
            { fill: fill, stroke: stroke, clip_path: node["clip-path"] }
          end

          def paints(fill, stroke, width, dash_array, line_cap, line_join, miter_limit = nil)
            key = [fill, stroke, width, dash_array, line_cap, line_join, miter_limit]
            paint_cache.fetch(key) do
              fill_paint = Svg::Paint.from_fill(fill)
              [
                fill_paint,
                Svg::Stroke.parse(stroke: stroke, width: width, dash_array: dash_array,
                                  line_cap: line_cap, line_join: line_join,
                                  miter_limit: miter_limit, fill: fill_paint)
              ].freeze
            end
          end

          # CONTEXT: one cache per Ractor. A drawing repeats a handful of
          # distinct attribute sets across thousands of elements, so each
          # Ractor remembers the pairs it parsed -- a shared table that kept
          # filling would be mutable global state, which no worker Ractor
          # can touch.
          def paint_cache
            Claricle.context.fetch(PAINT_CACHE_KEY) { PaintCache.new }
          end

          # The memo. Bounded, and locked: a Ractor may run several threads,
          # and they share one Context.
          class PaintCache
            def initialize
              @paints = {}
              @lock = Mutex.new
            end

            def fetch(key)
              @paints.fetch(key) do
                pair = yield
                remember(key, pair)
                pair
              end
            end

            private

            def remember(key, pair)
              @lock.synchronize do
                @paints[key.freeze] = pair if @paints.size < PAINT_CACHE_LIMIT
              end
            end
          end
          private_constant :PaintCache
        end
      end
    end
  end
end
