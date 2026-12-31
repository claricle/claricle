# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # DIB has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}). Its bytes carry no magic signature, so the
    # handler recognises the leading BITMAPCOREHEADER/BITMAPINFOHEADER size
    # and fields after every built-in probe has declined.
    class Dib < Base
      include HubConvert

      formats :dib

      # BITMAPCOREHEADER, BITMAPINFOHEADER, its V2/V3/V4/V5 extensions and
      # the OS/2 2.x 64-byte variant.
      HEADER_SIZES = [12, 40, 52, 56, 64, 108, 124].freeze
      CORE_HEADER = 12
      CORE_BIT_COUNTS = [1, 4, 8, 24].freeze
      INFO_BIT_COUNTS = [1, 4, 8, 16, 24, 32].freeze
      COMPRESSIONS = (0..6).to_a.freeze

      detect { |header| dib?(header) ? :dib : nil }

      class << self
        private

        def dib?(header)
          return false if header.bytesize < 4

          size = header.unpack1("V", offset: 0)
          return false unless HEADER_SIZES.include?(size) && header.bytesize >= size

          size == CORE_HEADER ? core_header?(header) : info_header?(header)
        end

        def core_header?(header)
          width, height, planes, bit_count = header.unpack("v4", offset: 4)
          width.positive? && height.positive? && planes == 1 && CORE_BIT_COUNTS.include?(bit_count)
        end

        def info_header?(header)
          width, height = header.unpack("l<2", offset: 4)
          planes, bit_count, compression = header.unpack("v2V", offset: 12)
          width.positive? && height != 0 && planes == 1 &&
            INFO_BIT_COUNTS.include?(bit_count) && COMPRESSIONS.include?(compression)
        end
      end
    end
  end
end
