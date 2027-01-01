# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # GIF has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1). Both
    # published versions open with their version tag, `GIF87a` or `GIF89a`.
    class Gif < Base
      include HubConvert

      formats :gif

      SIGNATURES = ["GIF87a".b.freeze, "GIF89a".b.freeze].freeze

      detect { |header| header.start_with?(*SIGNATURES) ? :gif : nil }
    end
  end
end
