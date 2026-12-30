# frozen_string_literal: true

require_relative "../models/issue"
require_relative "../models/location"

module Claricle
  module Handlers
    # Dispatches the PDF conformance lens (Eikogram::Pdf.validate) for the
    # named profile families and maps its diagnostics-v1 diagnostics into
    # Claricle's common issue model.
    class PdfProfiles
      PROFILE_LEVELS = {
        pdf_a: %i[a1b a1a a2b a2a a3b a3a a4].freeze,
        pdf_ua: nil,
        pdf_x: %i[x1a x3 x4 x6].freeze,
        pdf_vt: %i[vt1 vt2].freeze,
        pades: %i[b-b b-t b-lt b-lta].freeze,
        ltv: nil,
        pdf_2_af: nil,
        tagged_pdf: nil
      }.freeze
      PADES_LEVELS = {
        "b-b": :"B-B", "b-t": :"B-T",
        "b-lt": :"B-LT", "b-lta": :"B-LTA"
      }.freeze
      private_constant :PROFILE_LEVELS, :PADES_LEVELS

      def self.profiles = PROFILE_LEVELS.keys

      def self.levels_for(profile) = PROFILE_LEVELS.fetch(profile)

      def self.issues(document, profile, level)
        report = ::Eikogram::Pdf.validate(document, profile: profile,
                                                    level: level && delegate_level(profile, level))
        report.diagnostics.map { |diagnostic| issue(diagnostic) }
      end

      def self.delegate_level(profile, level)
        profile == :pades ? PADES_LEVELS.fetch(level) : level
      end
      private_class_method :delegate_level

      def self.issue(diagnostic)
        object = diagnostic.context["object"]
        location = object && Models::Location.new(node_path: object)
        Models::Issue.new(
          severity: diagnostic.severity,
          code: diagnostic.requirement_id,
          message: diagnostic.message,
          location: location
        )
      end
      private_class_method :issue
    end

    private_constant :PdfProfiles
  end
end
