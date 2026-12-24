# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # QR has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}). The hub's canonical QR bytes are the
    # standalone PNG rendering of the symbol, so a QR file on disk detects as
    # PNG; the QR lane is reached with an explicit `format: :qr` source or a
    # `to: :qr` target.
    class Qr < Base
      include HubConvert

      formats :qr
    end
  end
end
