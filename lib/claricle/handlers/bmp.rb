# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # BMP has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1).
    #
    # The two-byte `BM` signature alone is weak -- any file could start with
    # those letters -- so detection also requires the file header's reserved
    # fields to be zero, the DIB header size to be one of the published
    # header sizes, the header to be present in full, and the pixel data
    # offset to start after it. The DIB header sizes are the same set
    # Handlers::Dib recognises.
    class Bmp < Base
      include HubConvert

      formats :bmp

      SIGNATURE = "BM".b.freeze
      # BITMAPFILEHEADER is 14 bytes; the DIB header size follows it.
      FILE_HEADER_BYTES = 14
      RESERVED_OFFSET = 6
      RESERVED = "\x00\x00\x00\x00".b.freeze
      PIXEL_OFFSET_OFFSET = 10
      DIB_SIZE_OFFSET = 14
      DIB_SIZE_BYTES = 4
      # BITMAPCOREHEADER, BITMAPINFOHEADER, its V2/V3/V4/V5 extensions and
      # the OS/2 2.x 64-byte variant.
      DIB_HEADER_SIZES = [12, 40, 52, 56, 64, 108, 124].freeze

      detect { |header| bmp?(header) ? :bmp : nil }

      class << self
        private

        def bmp?(header)
          return false unless header.bytesize >= FILE_HEADER_BYTES + DIB_SIZE_BYTES
          return false unless header.byteslice(0, 2) == SIGNATURE
          return false unless header.byteslice(RESERVED_OFFSET, 4) == RESERVED

          dib_size = header.unpack1("V", offset: DIB_SIZE_OFFSET)
          return false unless DIB_HEADER_SIZES.include?(dib_size)
          return false unless header.bytesize >= FILE_HEADER_BYTES + dib_size

          pixel_offset = header.unpack1("V", offset: PIXEL_OFFSET_OFFSET)
          pixel_offset >= FILE_HEADER_BYTES + dib_size
        end
      end
    end
  end
end
