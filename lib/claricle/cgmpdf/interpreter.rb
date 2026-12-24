# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Walks the elements of the picture being drawn and decides, for each,
    # whether it is drawn, applied, passed over or reported. An element is
    # passed over silently only when it cannot change what the page shows:
    # delimiters, metafile descriptors, the precision and mode elements the
    # parser state already applied, bundle indices (every aspect source is
    # individual by default), the text and marker attributes (TEXT and
    # POLYMARKER are themselves reported) and external elements. Everything
    # else this renderer does not draw becomes a {Warning}.
    class Interpreter
      BEGIN_PICTURE_BODY = 4
      SCALING_MODE = 1
      BACKGROUND_COLOUR = 7
      COLOUR_TABLE = 34
      # LINE COLOUR, FILL COLOUR and EDGE COLOUR.
      COLOUR_ATTRIBUTES = [4, 23, 29].freeze
      # LINE TYPE and EDGE TYPE; type 1 is the solid line drawn anyway.
      LINE_TYPES = [2, 27].freeze
      SILENT = Ractor.make_shareable(
        { 2 => [2, 3, 4, 5, 6], 3 => [1, 2], 5 => [1, *5..21, 24, 25, 26], 7 => [1, 2] }
      )
      SUPPORTED_INTERIORS = %i[hollow solid empty].freeze

      def initialize(state:, picture:, sink:, warnings:)
        @state = state
        @picture = picture
        @sink = sink
        @warnings = warnings
        @attributes = Attributes.new
        @palette = Palette.new
        @primitives = Primitives.new(state)
        @descriptor = MetafileDescriptor.new(state: state, palette: @palette, warnings: warnings)
      end

      def element(element, in_picture:)
        @element = element
        return @descriptor.element(element) if element.element_class == 1
        return unless in_picture
        return @attributes.apply(element.identifier, reader.colour) if colour_attribute?
        return dispatch unless element.decode_error && !own_octets?

        warn(:undecodable_element, "its parameters do not match its data types")
      rescue RawReader::Short
        warn(:undecodable_element, "its parameters do not match its data types")
      end

      # Opens the page even when the picture drew nothing, so an empty
      # picture is still one page of the right size.
      def finish = painter

      private

      def dispatch
        case @element.element_class
        when 0 then painter if @element.identifier == BEGIN_PICTURE_BODY
        when 2 then picture_descriptor
        when 4 then primitive
        when 5 then attribute
        else unsupported unless silent?
        end
      end

      def picture_descriptor
        case @element.identifier
        when SCALING_MODE then scaling_mode(@element.parameters)
        when BACKGROUND_COLOUR then @background = @palette.direct(reader.background_colour, @state.colour_bits)
        else unsupported unless silent?
        end
      end

      # A metric scale factor that is not a positive number cannot size the
      # page, so the picture keeps abstract scaling and the fault is reported.
      def scaling_mode(parameters)
        @metric_factor = parameters.mode == :metric ? parameters.scale_factor.to_f : nil
        return if @metric_factor.nil? || (@metric_factor.finite? && @metric_factor.positive?)

        warn(:malformed_metafile, "metric scale factor #{@metric_factor} is not positive, " \
                                  "so the picture is drawn in abstract scaling")
        @metric_factor = nil
      end

      def primitive
        return unsupported unless Primitives.handles?(@element.identifier)

        kind, path, edges = @primitives.call(@element)
        return unless path

        kind == :line ? painter.line(path, @attributes) : area(path, edges)
      end

      def area(path, edges)
        style = @attributes.interior_style
        unless SUPPORTED_INTERIORS.include?(style)
          warn(:unsupported_attribute, "the #{style} interior style is drawn solid")
        end
        painter.area(path, @attributes, edges: edges || path)
      end

      def attribute
        identifier = @element.identifier
        if Attributes.handles?(identifier)
          correction = @attributes.apply(identifier, @element.parameters)
          return correction && warn(:malformed_metafile, correction)
        end
        return colour_table if identifier == COLOUR_TABLE
        return line_type if LINE_TYPES.include?(identifier)

        unsupported unless silent?
      end

      def colour_table = @palette.define(*reader.colour_table, @state.colour_bits)

      def line_type
        return if @element.parameters.value == 1

        warn(:unsupported_attribute, "line type #{@element.parameters.value} is drawn solid")
      end

      def painter
        @painter ||= begin
          frame = Frame.for(@picture.vdc_extent, vdc_type: @state.vdc_type, metric_factor: @metric_factor)
          Painter.new(@sink.open_page(frame, @background), frame, @palette, @state)
        end
      end

      # Decode these with the COLOUR INDEX PRECISION from MetafileDescriptor,
      # even when the parser accepted the octets at its default width.
      def colour_attribute? = @element.element_class == 5 && COLOUR_ATTRIBUTES.include?(@element.identifier)

      # BACKGROUND COLOUR is read from its octets here, so the gem's verdict
      # on them, made with the indexed-colour width, does not apply.
      def own_octets? = @element.element_class == 2 && @element.identifier == BACKGROUND_COLOUR

      def silent? = SILENT.fetch(@element.element_class, []).include?(@element.identifier)

      def unsupported = warn(:unsupported_element, "it is not drawn")

      def warn(code, reason)
        @warnings << Warning.new(code: code, element: @element.name, offset: @element.offset,
                                 message: "#{@element.name} at octet #{@element.offset}: #{reason}")
      end

      def reader = RawReader.new(@element.octets, @state)
    end
  end
end
