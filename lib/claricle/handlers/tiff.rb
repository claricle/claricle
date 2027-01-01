# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # TIFF has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1). The bytes
    # start with the byte-order mark and the 42 version number, little-endian
    # (`II*\0`) or big-endian (`MM\0*`).
    class Tiff < Base
      include HubConvert

      formats :tiff

      LITTLE_ENDIAN = "II*\x00".b.freeze
      BIG_ENDIAN = "MM\x00*".b.freeze

      detect do |header|
        header.start_with?(LITTLE_ENDIAN, BIG_ENDIAN) ? :tiff : nil
      end
    end
  end
end
