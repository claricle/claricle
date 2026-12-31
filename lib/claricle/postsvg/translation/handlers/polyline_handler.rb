# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      module Handlers
        class PolylineHandler
          extend Shared

          def self.call(element, context)
            context.emitter.emit(Model::Operators::GraphicsState::Gsave.new)
            emit_transform(element, context)
            context.emitter.emit(Model::Operators::Path::Newpath.new)
            pairs = point_pairs(element, "polyline")
            pairs.each_with_index do |(x, y), idx|
              if idx.zero?
                context.emitter.emit(Model::Operators::Path::Moveto.new(x: x,
                                                                        y: y))
              else
                context.emitter.emit(Model::Operators::Path::Lineto.new(x: x,
                                                                        y: y))
              end
            end
            emit_paint(element, context)
            context.emitter.emit(Model::Operators::GraphicsState::Grestore.new)
            xs = pairs.map(&:first)
            ys = pairs.map(&:last)
            expand_bbox(context, xs.min, ys.min, xs.max, ys.max) if xs.any?
          end
        end
      end
    end
  end
end
