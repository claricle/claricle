# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # WebP has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1). A WebP file
    # is a RIFF container whose form type is `WEBP`: the task says only those
    # two four-byte tags, at offsets 0 and 8.
    class Webp < Base
      include HubConvert

      formats :webp

      RIFF = "RIFF".b.freeze
      WEBP = "WEBP".b.freeze
      HEADER_BYTES = 12

      detect { |header| webp?(header) ? :webp : nil }

      class << self
        private

        def webp?(header)
          header.bytesize >= HEADER_BYTES &&
            header.byteslice(0, 4) == RIFF &&
            header.byteslice(8, 4) == WEBP
        end
      end
    end
  end
end
