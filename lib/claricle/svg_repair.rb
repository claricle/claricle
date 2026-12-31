# frozen_string_literal: true

require "digest"

require_relative "compat"
require_relative "models/repair"
require_relative "svg_repair/root_scanner"
require_relative "svg_repair/prepass"
require_relative "svg_repair/namespace_declaration"
require_relative "svg_repair/engine"

module Claricle
  # Claricle's own deterministic repair layer for SVG. It combines a tiny
  # well-formedness pre-pass (XML 1.0 illegal characters, a misplaced XML
  # declaration, a missing root SVG namespace declaration) with a curated
  # subset of the eikogram-svg remediation engine. Remediations that change
  # rendered appearance (colour/font conversion), remove content (invalid
  # id references, foreign-namespace elements), or touch the network/files
  # (font/image embedding) are deliberately excluded.
  module SvgRepair
    SVG_NAMESPACE = "http://www.w3.org/2000/svg"

    # Deterministic, local, and recorded in the result. Remediation classes
    # not named here are never run, even when the profile lists them.
    SAFE_REMEDIATIONS = %w[
      ViewboxRemediation
      NamespaceAttributeRemediation
      StylePromotionRemediation
      DisallowedAttributeRemediation
      NoExternalCssRemediation
    ].freeze
    RepairState = Data.define(:image, :profile, :handler, :initial, :pre_bytes)
    private_constant :RepairState

    module_function

    def safe_remediation?(remediation)
      SAFE_REMEDIATIONS.include?(remediation.class.name.to_s.split("::").last)
    end

    # Whether bytes are markup whose root element is named svg even though
    # the detector rejected them (typically because the root has no SVG
    # namespace declaration yet). Repair uses this only to reach its own
    # namespace repair; detection itself stays strict.
    def svg_candidate?(bytes)
      return false unless Prepass.utf8_text?(bytes)

      text, = Prepass.split_utf8_bom(bytes)
      found = RootScanner.root_tag(text.gsub(Prepass::ILLEGAL_XML_CHARACTERS, ""))
      found && found[:qname].split(":", 2).last == "svg"
    end

    # Requirement id => first safe remediation id targeting it, in profile
    # order. Used by ConformanceMapper to attach actionable hints to issues.
    def remediation_hints(profile)
      return {} if profile.nil?

      profile_obj = ::Eikogram::Svg::Conform::Profiles.get(profile)
      Array(profile_obj.remediations).each_with_object({}) do |remediation, hints|
        next unless safe_remediation?(remediation)

        remediation.targets.to_a.each { |target| hints[target.to_s] ||= remediation.id.to_s }
      end
    rescue StandardError
      {}
    end

    # Returns the RepairResult for one SVG image under the selected profile.
    def repair(image, profile:, handler:)
      original = image.content
      pre_fixes, pre_bytes = Prepass.run(original)
      initial = pre_fixes.empty? ? handler.conformance_issues(image, profile: profile) : nil
      return result(image, profile, [], initial, original) if pre_fixes.empty? && initial.empty?

      engine_fixes, engine_bytes = Engine.run(pre_bytes, profile)
      state = RepairState.new(image: image, profile: profile, handler: handler,
                              initial: initial, pre_bytes: pre_bytes)
      conclude(state, pre_fixes + engine_fixes, engine_bytes)
    end

    def conclude(state, fixes, engine_bytes)
      return result(state.image, state.profile, [], state.initial, state.pre_bytes) if fixes.empty?

      output = engine_bytes || state.pre_bytes
      final_issues = state.handler.conformance_issues(Image.from_content(output, format: :svg),
                                                      profile: state.profile)
      result(state.image, state.profile, fixes, final_issues, output)
    end

    def result(image, profile, fixes, issues, output)
      Models::RepairResult.new(
        source_path: image.path, format: image.format.to_s, profile: profile.to_s,
        validator_version: ::Eikogram::Svg::VERSION, fixes: fixes, issues: issues,
        output: output, output_bytes: output.bytesize,
        output_sha256: Digest::SHA256.hexdigest(output)
      )
    end

    private_class_method :conclude, :result
  end

  private_constant :SvgRepair
end
