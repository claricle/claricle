# frozen_string_literal: true

module Claricle
  module Postsvg
    # Shared options for both directions. Frozen on construction.
    class Options
      attr_reader :eps, :width, :height, :viewbox_override, :verbose, :page_size,
                  :text, :fonts, :font_provider

      DEFAULT_PAGE_SIZE = [595, 842].freeze # A4 in PostScript points

      def initialize(eps: false, width: nil, height: nil, viewbox_override: nil,
                     verbose: false, page_size: nil, text: :text, fonts: {}, font_provider: nil)
        raise ArgumentError, "text must be :text or :path, got #{text.inspect}" unless %i[text path].include?(text)

        @eps = eps
        @width = width
        @height = height
        @viewbox_override = viewbox_override
        @verbose = verbose
        @page_size = page_size || DEFAULT_PAGE_SIZE
        @text = text
        @font_provider = font_provider
        @fonts = fonts.to_h do |name, path|
          raise ArgumentError, "fonts keys must be String font names, got #{name.inspect}" unless name.is_a?(String)

          [name.dup.freeze, path.dup.freeze]
        end.freeze
        freeze
      end

      def to_h
        {
          eps: @eps, width: @width, height: @height,
          viewbox_override: @viewbox_override, verbose: @verbose,
          page_size: @page_size, text: @text, fonts: @fonts, font_provider: @font_provider
        }
      end
    end
  end
end
