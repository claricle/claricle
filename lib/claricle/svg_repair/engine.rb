# frozen_string_literal: true

module Claricle
  module SvgRepair
    # Runs the profile's curated safe remediations against the eikogram DOM
    # and returns stable fix records plus serialized bytes only when a
    # change actually happened.
    module Engine
      CHANGE_KEYS = %w[type description message node_name node attribute_name
                       attribute namespace_uri href url].freeze
      private_constant :CHANGE_KEYS

      module_function

      def run(bytes, profile)
        document = ::Eikogram::Svg::Conform::Document.from_content(bytes)
        profile_obj = ::Eikogram::Svg::Conform::Profiles.get(profile)
        fixes = apply(document, profile_obj)
        fixes.empty? ? [[], nil] : [fixes, document.to_xml.b]
      rescue ::Eikogram::Svg::Conform::ParseError, ::Moxml::ParseError,
             ::Leptris::XML::ParseError, ::EncodingError, ::ArgumentError
        [[], nil]
      end

      def apply(document, profile_obj)
        failed = profile_obj.validate(document).failed_requirements
        Array(profile_obj.remediations).filter_map do |remediation|
          apply_one(document, remediation, failed)
        end
      end

      def apply_one(document, remediation, failed)
        return unless SvgRepair.safe_remediation?(remediation)

        applied = remediation.execute(document, failed)
        return unless applied.success? && applied.changes_made.any?

        remediation_fix(remediation, applied.changes_made)
      end

      def remediation_fix(remediation, changes)
        Models::RepairFix.new(
          code: remediation.id.to_s,
          message: remediation_message(remediation),
          details: remediation_details(remediation, changes)
        )
      end

      def remediation_message(remediation)
        description = remediation.description.to_s
        description.empty? ? "Applied #{remediation.id}" : description
      end

      def remediation_details(remediation, changes)
        {
          "remediation" => remediation.class.name.to_s.split("::").last,
          "targets" => remediation.targets.to_a.map(&:to_s),
          "changes" => changes.map { |change| stable_change(change) }
        }
      end

      # Strip volatile fields (timestamps and DOM-bound attribute sets) so
      # two repairs of the same bytes serialize identically.
      def stable_change(change)
        CHANGE_KEYS.each_with_object({}) do |key, stable|
          value = change[key.to_sym] || change[key]
          stable[key] = value.to_s unless value.nil?
        end
      end

      private_class_method :apply, :apply_one, :remediation_fix, :remediation_message,
                           :remediation_details, :stable_change
    end
  end
end
