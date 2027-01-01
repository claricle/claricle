# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # JPEG has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1). The bytes
    # are recognised in Ruby by the SOI marker followed by the first byte of
    # the next marker.
    class Jpeg < Base
      include HubConvert

      formats :jpeg

      SIGNATURE = "\xFF\xD8\xFF".b.freeze

      detect { |header| header.start_with?(SIGNATURE) ? :jpeg : nil }
    end
  end
end
