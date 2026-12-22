# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      module Handlers
        # SVG `<text>`. Emits a complete PS text sequence:
        #
        #   /<font-family> findfont
        #   <font-size> scalefont
        #   setfont
        #   <x> <y> translate
        #   1 -1 scale
        #   0 0 moveto
        #   (text) show
        #
        # Real font metrics (kerning, ligatures, glyph substitution) are
        # tracked in TODO.roadmap/20-font-and-text.md. The shape of the
        # emitted sequence matches PLRM §5 so PS interpreters that DO
        # have the named font will render the text correctly.
        class TextHandler
          extend Shared

          def self.call(element, context)
            context.emitter.emit(Model::Operators::GraphicsState::Gsave.new)
            emit_transform(element, context)
            record_paint_reference(element.fill, context, :fill, kind: :approximated)
            emit_fill(element, context) if element.fill&.color?
            record_text_losses(element, context)

            font_name = font_name_value(element)
            context.emitter.emit(Model::Operators::Font::Findfont.new(name: font_name))
            context.emitter.emit(Model::Operators::Font::Scalefont.new(
                                   font: Model::Computed.new(operator_keyword: "findfont"),
                                   size: element.font_size,
                                 ))
            context.emitter.emit(Model::Operators::Font::Setfont.new(
                                   font: Model::Computed.new(operator_keyword: "scalefont"),
                                 ))
            # The document transform converts SVG's downward y axis to PS.
            # Restore upward font space around the baseline without undoing
            # the authored text/group transforms or moving the anchor.
            context.emitter.emit(Model::Operators::Transformations::Translate.new(
                                   tx: element.x, ty: element.y,
                                 ))
            context.emitter.emit(Model::Operators::Transformations::Scale.new(sx: 1, sy: -1))
            context.emitter.emit(Model::Operators::Path::Moveto.new(x: 0, y: 0))
            context.emitter.emit(Model::Operators::Font::Show.new(text: element.content.to_s))

            context.emitter.emit(Model::Operators::GraphicsState::Grestore.new)
            context.record_loss(feature: :text, kind: :approximated,
                                detail: "text bounds estimated without font metrics")
            expand_bbox(context,
                        element.x, element.y,
                        element.x + (element.content.to_s.length * element.font_size / 2.0),
                        element.y + element.font_size)
          end

          def self.record_text_losses(element, context)
            if element.stroke_paint&.color? || element.stroke_paint&.reference?
              context.record_loss(feature: :text, kind: :dropped,
                                  detail: "text stroke omitted")
            end

            if element.font_family.to_s.include?(",")
              context.record_loss(feature: :text, kind: :approximated,
                                  detail: "using only the first font family")
            end
          end
          private_class_method :record_text_losses

          # Strip quotes; SVG allows comma-separated fallback list,
          # take the first family.
          def self.font_name_value(element)
            raw = element.font_family.to_s
            raw = raw.gsub(/["']/, "")
            raw.split(",").first.to_s.strip
          end
          private_class_method :font_name_value
        end
      end
    end
  end
end
