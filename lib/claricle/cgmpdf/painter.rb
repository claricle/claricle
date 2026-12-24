# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Paints built paths onto the page canvas with the attributes in force.
    # Every primitive sets its own colour and width, so no operator depends
    # on what an earlier primitive left behind.
    #
    # A filled area follows its interior style: solid fills with the fill
    # colour (even-odd, the CGM fill rule), hollow strokes the boundary in
    # the fill colour with the nominal line, empty and unsupported styles
    # draw no interior. A visible edge is then stroked with the edge colour
    # and width.
    class Painter
      def initialize(canvas, frame, palette, state)
        @canvas = canvas
        @frame = frame
        @palette = palette
        @state = state
      end

      def line(path, attributes)
        stroke(path, attributes.line_colour, @frame.width_in_vdc(attributes.line_width))
      end

      def text(parameters, attributes, fonts)
        font = Text.font(fonts, attributes.font_index)
        @canvas.fill_color([:rgb, *rgb(attributes.text_colour)])
        Text.new(@canvas, @frame, attributes, font || :Helvetica).draw(parameters)
        "font index #{attributes.font_index} falls back to Helvetica" unless font
      end

      def area(path, attributes, edges: path)
        interior(path, attributes)
        return unless attributes.edge_visible? && !edges.empty?

        stroke(edges, attributes.edge_colour, @frame.width_in_vdc(attributes.edge_width))
      end

      private

      def interior(path, attributes)
        case attributes.interior_style
        when :hollow then stroke(path, attributes.fill_colour, @frame.nominal_width)
        when :solid then fill(path, attributes.fill_colour)
        end
      end

      def stroke(path, colour, width)
        @canvas.stroke_color([:rgb, *rgb(colour)])
        @canvas.line_width = @frame.vdc_number(width)
        path.emit(@canvas, @frame)
        @canvas.stroke
      end

      def fill(path, colour)
        @canvas.fill_color([:rgb, *rgb(colour)])
        path.emit(@canvas, @frame)
        @canvas.fill(rule: :even_odd)
      end

      def rgb(colour) = @palette.rgb(colour, @state.colour_bits)
    end
  end
end
