# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Horizontal TEXT and RESTRICTED TEXT. Measure the encoded bytes with
    # the same standard font that the PDF writer uses for the page resource.
    class Text
      FACES = Ractor.make_shareable(
        { "helvetica" => %i[Helvetica Helvetica-Bold Helvetica-Oblique Helvetica-BoldOblique],
          "times" => %i[Times-Roman Times-Bold Times-Italic Times-BoldItalic],
          "courier" => %i[Courier Courier-Bold Courier-Oblique Courier-BoldOblique] }
      )

      def self.handles?(identifier) = [4, 5].include?(identifier)

      # FONT LIST is one-based. Only pass known PDF names to the font loader.
      def self.font(names, index)
        return unless index.between?(1, names.length)

        name = names[index - 1].downcase.delete(" _,-")
        return :Symbol if name == "symbol"
        return :ZapfDingbats if name == "zapfdingbats"

        family = name.gsub(/bold|italic|oblique|roman|regular|medium|new/, "")
        faces = FACES[family]
        return unless faces

        style = name.include?("bold") ? 1 : 0
        style += 2 if name.match?(/italic|oblique/)
        faces[style]
      end

      def initialize(canvas, frame, attributes, font)
        @canvas = canvas
        @frame = frame
        @fonts = canvas.document.fonts
        @font = @fonts.add(font)
        @metrics = @fonts.metrics_for(@font) || {}
        @cap_height = (@metrics[:cap_height] || 700) / 1000.0
        @height = attributes.character_height || frame.default_character_height
        @horizontal, @vertical, @continuous_x, @continuous_y = attributes.alignment
      end

      def draw(parameters)
        @string = parameters.characters.b
        return if @string.empty?

        # CGM measures capitals from the baseline. PDF Tf scales the whole em.
        @size = @height / @cap_height
        restrict(parameters) if parameters.respond_to?(:delta_width)
        return unless @size.positive?

        draw_at(parameters.position)
      end

      private

      def draw_at(point)
        matrix = @frame.text_matrix(point)
        if matrix
          @canvas.concat(*matrix) { show(0, 0) }
        else
          show(point.x, point.y)
        end
      end

      # Reduce both dimensions together, without enlarging short strings.
      def restrict(parameters)
        @size = [@size, parameters.delta_height.to_f.abs / @cap_height].min
        advance = width
        limit = parameters.delta_width.to_f.abs
        @size *= limit / advance if advance > limit
      end

      def width = @fonts.measure_text(@string, font: @font, size: @size)

      def show(anchor_x, anchor_y)
        origin = [@frame.vdc_number(anchor_x - horizontal_offset), @frame.vdc_number(anchor_y - vertical_offset)]
        @canvas.text(@string, at: origin, font: @font, size: @frame.vdc_number(@size))
      end

      def horizontal_offset
        case @horizontal
        when 2 then width / 2.0
        when 3 then width
        when 4 then width * @continuous_x
        else 0 # normal or left
        end
      end

      def vertical_offset
        cap = @cap_height * @size
        case @vertical
        when 1 then @metrics.fetch(:ascent, 800) * @size / 1000.0
        when 2 then cap
        when 3 then cap / 2.0
        when 5 then @metrics.fetch(:descent, -200) * @size / 1000.0
        when 6 then cap * @continuous_y
        else 0 # normal or base
        end
      end
    end
  end
end
