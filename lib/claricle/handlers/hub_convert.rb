# frozen_string_literal: true

require_relative "../hub_conversion"
require_relative "../native"

module Claricle
  module Handlers
    # The handler mixin for a format whose conversions run through the native
    # hub lane ({Claricle::HubConversion}); included by the hub-only format
    # handlers and by the handlers that previously had no convert path at all.
    #
    # The lane is the only convert implementation these handlers have, so the
    # derived capability follows the library's availability: with no loadable
    # hub library the format cannot convert and `formats` must not say it can.
    module HubConvert
      def self.included(base) = base.extend(ClassMethods)

      module ClassMethods
        def capabilities
          capabilities = super
          return capabilities if Claricle::Native.available?

          capabilities - [:convert]
        end
      end

      def convert(image, to:)
        HubConversion.convert(image, to: to)
      end
    end
  end
end
