# frozen_string_literal: true

require_relative "base"
require_relative "location"

module Claricle
  module Models
    class Issue < Base
      SEVERITIES = %w[error warning info].freeze

      attribute :severity, :string, values: SEVERITIES, required: true
      attribute :code, :string
      attribute :message, :string, required: true
      attribute :location, Location
      # Optional, additive wire field: the deterministic remediation (a
      # profile remediation id such as "viewbox_generation") that can
      # repair this issue, when one exists and is safe to run. Absent for
      # formats and issues without a deterministic repair.
      attribute :remediation, :string

      key_value do
        map "severity", to: :severity
        map "code", to: :code
        map "message", to: :message
        map "location", to: :location
        map "remediation", to: :remediation
      end

      private

      def nested_models
        [location].compact
      end
    end
  end
end
