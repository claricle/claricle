# frozen_string_literal: true

module Claricle
  module Postsvg
    # Top-level orchestrator for PS -> SVG. Owns lifecycle: BoundingBox
    # pre-scan, builder open/close, visitor dispatch.
    class Renderer
      MAX_OUTPUT_BYTES = 100 * 1024 * 1024

      def self.call(program, options = Options.new)
        new(program, options).call
      end

      # Returns the rendered SVG and the ledger of losses recorded while
      # rendering. @api private
      def self.call_with_ledger(program, options = Options.new)
        renderer = new(program, options)
        [renderer.call, renderer.ledger]
      end

      attr_reader :program, :options, :builder, :visitor, :ledger

      def initialize(program, options)
        unless program.is_a?(Model::Program)
          raise ArgumentError,
                "program must be a Model::Program"
        end

        @program = program
        @options = options
        @builder = SvgBuilder.new
        @ledger = Ledger.new
        @visitor = Visitors::PsVisitor.new(builder: @builder, ledger: @ledger, options: @options)
      end

      def call
        open_svg
        wrap_y_flip do
          visitor.visit_program(program)
        rescue Eikogram::Postscript::QuitSignal
          # PS +quit+ ends program execution; suppress and finalize SVG.
        end
        builder.close_svg
        result = builder.to_s
        enforce_size_limit(result)
        result
      end

      private

      def open_svg
        viewbox, width, height = compute_viewbox
        builder.open_svg(viewbox: viewbox, width: width, height: height)
      end

      def wrap_y_flip
        builder.open_y_flip_group
        yield
        builder.close_group
      end

      # Determine viewBox from (1) explicit override, (2) header
      # BoundingBox / HiResBoundingBox, (3) default A4 page size.
      def compute_viewbox
        return options_viewbox if options_viewbox

        bbox = program.header.hires_bounding_box || program.header.bounding_box
        return bounding_box_viewbox(*bbox) if bbox

        width, height = options.page_size
        record_default_page_size if options.page_size == Options::DEFAULT_PAGE_SIZE
        ["0 0 #{FormatNumber.call(width)} #{FormatNumber.call(height)}", width, height]
      end

      def bounding_box_viewbox(llx, lly, urx, ury)
        width = urx - llx
        height = ury - lly
        values = [llx, lly, width, height]
        raise RenderError, "non-finite bounding box" unless values.all?(&:finite?)

        [values.map { |value| FormatNumber.call(value) }.join(" "), width, height]
      end

      # The canvas is invented when the program states no bounding box and
      # the caller configured no page size: the content is intact, but the
      # output dimensions are an assumption.
      def record_default_page_size
        @ledger.record(direction: :ps_to_svg, feature: "bounding box",
                       kind: :approximated,
                       detail: "no %%BoundingBox in the DSC header; " \
                               "using the default A4 page size")
      end

      def options_viewbox
        return nil unless options.viewbox_override

        vb = options.viewbox_override
        return vb if vb.is_a?(Array) && vb.length == 4

        [vb, nil, nil]
      end

      def enforce_size_limit(result)
        return unless result.bytesize > MAX_OUTPUT_BYTES

        raise SizeLimitError,
              "SVG output #{result.bytesize} bytes exceeds limit #{MAX_OUTPUT_BYTES}"
      end
    end
  end
end
