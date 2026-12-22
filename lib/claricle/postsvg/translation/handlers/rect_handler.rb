# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      module Handlers
        class RectHandler
          extend Shared

          def self.call(element, context)
            context.emitter.emit(Model::Operators::GraphicsState::Gsave.new)
            emit_transform(element, context)
            record_corner_loss(element, context)
            context.emitter.emit(Model::Operators::Path::Newpath.new)
            x = element.x
            y = element.y
            w = element.width
            h = element.height
            context.emitter.emit(Model::Operators::Path::Moveto.new(x: x, y: y))
            context.emitter.emit(Model::Operators::Path::Rlineto.new(dx: w,
                                                                     dy: 0))
            context.emitter.emit(Model::Operators::Path::Rlineto.new(dx: 0,
                                                                     dy: h))
            context.emitter.emit(Model::Operators::Path::Rlineto.new(dx: -w,
                                                                     dy: 0))
            context.emitter.emit(Model::Operators::Path::Closepath.new)
            emit_paint(element, context)
            context.emitter.emit(Model::Operators::GraphicsState::Grestore.new)
            expand_bbox(context, x, y, x + w, y + h)
          end

          # The rectangle is emitted with square corners, so authored corner
          # radii are a loss.
          def self.record_corner_loss(element, context)
            return unless element.rx || element.ry

            context.record_loss(feature: "rect rx/ry", kind: :dropped,
                                detail: "rounded corners are not emitted; the " \
                                        "rectangle is square-cornered")
          end
          private_class_method :record_corner_loss
        end
      end
    end
  end
end
