# frozen_string_literal: true

require_relative "base"
require_relative "hub_convert"

module Claricle
  module Handlers
    # CGM has no Ruby inspection or conformance implementation: it is a hub
    # format, convertible through the native hub lane
    # ({Claricle::HubConversion}).
    class Cgm < Base
      include HubConvert

      formats :cgm
    end
  end
end
