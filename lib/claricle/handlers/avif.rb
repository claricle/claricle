# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"
require_relative "../iso_bmff"

module Claricle
  module Handlers
    # AVIF has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1). An AVIF file
    # is an ISO-BMFF `ftyp` box whose major or compatible brands include
    # `avif` or `avis`.
    class Avif < Base
      include HubConvert

      formats :avif

      BRANDS = %w[avif avis].map { |brand| brand.b.freeze }.freeze

      detect { |header| IsoBmff.brand?(header, BRANDS) ? :avif : nil }
    end
  end
end
