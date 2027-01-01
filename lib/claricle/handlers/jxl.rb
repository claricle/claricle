# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"
require_relative "../iso_bmff"

module Claricle
  module Handlers
    # JPEG XL has no Ruby inspection or conformance implementation: it is a
    # hub format, convertible through the native hub lane
    # ({Claricle::HubConversion}) when the loaded hub library carries the
    # raster codec lane (claricle 0.4.12 / claricle-ffi 0.1.1).
    #
    # A bare codestream opens with its two-byte signature `FF 0A`. The
    # ISO-BMFF container opens with the 12-byte `JXL ` signature box, then a
    # `ftyp` box whose brand is `jxl `; a file that starts directly with
    # that `ftyp` box is accepted too.
    class Jxl < Base
      include HubConvert

      formats :jxl

      BARE_SIGNATURE = "\xFF\x0A".b.freeze
      CONTAINER_SIGNATURE = "\x00\x00\x00\x0CJXL \x0D\x0A\x87\x0A".b.freeze
      BRANDS = ["jxl ".b.freeze].freeze

      detect { |header| jxl?(header) ? :jxl : nil }

      class << self
        private

        def jxl?(header)
          header.start_with?(BARE_SIGNATURE, CONTAINER_SIGNATURE) ||
            IsoBmff.brand?(header, BRANDS)
        end
      end
    end
  end
end
