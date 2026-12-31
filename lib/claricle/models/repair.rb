# frozen_string_literal: true

require_relative "base"
require_relative "conversion"
require_relative "free_form_hash"
require_relative "issue"
require_relative "metadata"
require_relative "uncoerced_integer"

module Claricle
  module Models
    # One deterministic change a repair applied. `code` is the remediations
    # id from the profile (or a Claricle-owned code for the well-formedness
    # pre-pass), `message` is a concise human description, and `details` is
    # the machine-readable change record with timestamps removed.
    class RepairFix < Base
      include Metadata

      attribute :code, :string, required: true
      attribute :message, :string, required: true
      attribute :details, FreeFormHash

      key_value do
        map "code", to: :code
        map "message", to: :message
        map "details", to: :details, render_empty: true
      end

      # Same reader shape as Inspection#meta: the generated lutaml reader
      # doubles as the builder setter, so the override has to accept both.
      def details(*args)
        unless args.empty?
          self.details = args.first
          return args.first
        end

        unwrap_meta(@details)
      end

      private

      def validate_types
        super
        canonical = canonical_meta(details, "details")
        @details = canonical unless object_frozen?(self)
      end
    end

    # What `Claricle.repair` decided and produced. `valid` grades the
    # REMAINING issues after re-validation with Report's tri-state rule, so
    # a clean repair is "yes", an unrepaired error is "no", and warnings
    # alone are "suspicious". `changed` records whether any fix was applied.
    # `output` is the candidate bytes (the source bytes unchanged when no
    # fix applied); `output_path` is set only when they were written.
    class RepairResult < Base
      VALID_VALUES = %w[yes suspicious no].freeze
      private_constant :VALID_VALUES

      attribute :source_path, :string
      attribute :format, :string
      attribute :profile, :string
      attribute :validator_version, :string
      attribute :fixes, RepairFix, collection: true
      attribute :issues, Issue, collection: true
      attribute :valid, :string, values: VALID_VALUES, required: true
      attribute :changed, :boolean, required: true
      attribute :output_path, :string
      attribute :output_sha256, :string
      attribute :output_bytes, UncoercedInteger
      attribute :output, BinaryContent

      key_value do
        map "source_path", to: :source_path
        map "format", to: :format
        map "profile", to: :profile
        map "validator_version", to: :validator_version
        map "fixes", to: :fixes, render_empty: true
        map "issues", to: :issues, render_empty: true
        map "valid", to: :valid
        map "changed", to: :changed
        map "output_path", to: :output_path
        map "output_sha256", to: :output_sha256
        map "output_bytes", to: :output_bytes
        # `output` is deliberately unmapped, matching Models::Conversion#content:
        # the bytes are an in-memory payload, not part of the JSON document.
      end

      # Same builder-compatible reader shape as Conversion#content.
      def output(*args)
        unless args.empty?
          self.output = args.first
          return args.first
        end

        @output&.value
      end

      # Built with the write destination once the caller has actually
      # written the bytes through Writer.
      def with_output_path(path)
        self.class.new(source_path: source_path, format: format, profile: profile,
                       validator_version: validator_version, fixes: fixes,
                       issues: issues, valid: valid, changed: changed,
                       output_path: path, output_sha256: output_sha256,
                       output_bytes: output_bytes, output: output)
      end

      private

      def normalize
        self.fixes = [] if fixes.nil?
        self.issues = [] if issues.nil?
        self.valid = derived_valid
        self.changed = fixes.any?
      end

      # Report's D8 rule: errors first, then warnings, infos never downgrade.
      def derived_valid
        return "no" if issues.any? { |issue| issue.severity == "error" }
        return "suspicious" if issues.any? { |issue| issue.severity == "warning" }

        "yes"
      end

      def validate_types
        super
        bytes = output_bytes
        unless bytes.nil? || (bytes.is_a?(::Integer) && !bytes.negative?)
          refuse(:output_bytes, "a non-negative integer", bytes.inspect)
        end

        sha = output_sha256
        return if sha.nil? || (sha.is_a?(::String) && /\A[0-9a-f]{64}\z/.match?(sha))

        refuse(:output_sha256, "a lowercase hex sha256 digest", sha.inspect)
      end

      def nested_models
        fixes + issues
      end
    end
  end
end
