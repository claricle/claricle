# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"
require_relative "../iso_bmff"

module Claricle
  module Handlers
    # HEIC has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1). A HEIF/HEIC
    # file is an ISO-BMFF `ftyp` box whose major or compatible brands include
    # one of the HEIF brands below. An AVIF file carrying a shared `mif1`
    # compatible brand is claimed by Handlers::Avif first (handler classes
    # are tried in name order).
    class Heic < Base
      include HubConvert

      formats :heic

      BRANDS = %w[heic heix hevc hevx mif1 msf1 heim heis hevm hevs]
               .map { |brand| brand.b.freeze }.freeze

      detect { |header| IsoBmff.brand?(header, BRANDS) ? :heic : nil }
    end
  end
end
