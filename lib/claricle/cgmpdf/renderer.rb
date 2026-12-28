# frozen_string_literal: true

require "digest"
require "stringio"
require "eikogram-cgm"
require "eikogram-pdf"

module Claricle
  module Cgmpdf
    # Parses the metafile, replays the parser state over its elements so the
    # raw parameter lists can be read with the right widths, hands the first
    # picture to the {Interpreter}, and writes the one-page PDF.
    #
    # The output is deterministic: a fresh document carries no Info dates,
    # and both file identifiers are the first 128 bits of the metafile's
    # SHA-256.
    class Renderer
      IDENTITY = [1, 0, 0, 1, 0, 0].freeze

      def initialize(octets)
        @octets = ::String.new(octets).b
      end

      def render
        document, pictures = read
        picture = pictures.first
        raise Error, "the metafile has no picture to draw" unless picture

        @pdf = ::Eikogram::Pdf::Document.new
        warnings = []
        interpret(document, picture, warnings)
        Result.new(pdf: write, warnings: in_stream_order(warnings + stream_warnings(document)))
      end

      # Called by the interpreter once the picture descriptor has been read:
      # adds the page, paints the background, clips to the page box and
      # maps VDC onto it.
      def open_page(frame, background)
        page = @pdf.pages.add(media_box: frame.media_box)
        # Inherit the font resources that Document#fonts adds to the page tree.
        canvas = ::Eikogram::Pdf::Content::Canvas.new(page.canvas.stream, document: @pdf)
        paint_background(canvas, frame, background) if background
        canvas.rectangle(*frame.media_box).clip
        canvas.concat(*frame.matrix) unless frame.matrix == IDENTITY
        canvas
      end

      private

      # The parsed document and its pictures. eikogram-cgm is meant never to
      # raise for a fault in the metafile, but its picture scan fails on a
      # picture with no END PICTURE; whatever it raises leaves here as a
      # typed {Error}, never as an untyped one.
      def read
        document = ::Eikogram::Cgm.parse(@octets)
        [document, document.pictures]
      rescue StandardError => e
        raise Error, "the metafile could not be read (#{e.class}: #{e.message})"
      end

      def interpret(document, picture, warnings)
        state = ::Eikogram::Cgm::State.defaults
        interpreter = Interpreter.new(state: state, picture: picture, sink: self, warnings: warnings)
        last = picture.end_index || document.elements.size
        document.elements.each_with_index do |element, index|
          interpreter.element(element, in_picture: index.between?(picture.start_index, last))
          transition(state, element)
        end
        interpreter.finish
      end

      # The same state change the parser made after this element, so the
      # next raw parameter list is read with the widths the parser used.
      def transition(state, element)
        spec = ::Eikogram::Cgm::Catalogue.resolve(element.element_class, element.identifier)
        state.apply(spec.apply, element.parameters) if spec.apply && !element.decode_error
      end

      # Faults in the element stream itself, and every picture after the
      # first. A parameter list that does not decode is reported by the
      # interpreter instead, and only when it is in the drawn picture.
      def stream_warnings(document)
        faults = document.errors.grep_v(::Eikogram::Cgm::BadLength).map do |error|
          Warning.new(code: :malformed_metafile, element: nil, offset: error.offset, message: error.message)
        end
        faults + document.pictures.drop(1).map { |picture| skipped(document, picture) }
      end

      def in_stream_order(warnings)
        warnings.each_with_index.sort_by { |warning, index| [warning.offset.to_i, index] }.map(&:first).freeze
      end

      def skipped(document, picture)
        offset = document.elements[picture.start_index].offset
        Warning.new(code: :skipped_picture, element: "BEGIN PICTURE", offset: offset,
                    message: "picture #{picture.name.inspect} at octet #{offset}: only the first picture is drawn")
      end

      def paint_background(canvas, frame, rgb)
        canvas.fill_color([:rgb, *rgb])
        canvas.rectangle(*frame.media_box).fill
      end

      def write
        identifier = Digest::SHA256.digest(@octets)[0, 16]
        @pdf.trailer[:ID] = [identifier, identifier]
        output = StringIO.new("".b)
        ::Eikogram::Pdf::Writer.write(@pdf, output)
        output.string
      end
    end
  end
end
