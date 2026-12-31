# frozen_string_literal: true

require_relative "../models/issue"
require_relative "../models/location"
require_relative "../models/report"

module Claricle
  module Handlers
    # Dispatches the embedded PostScript conformance lens
    # (Eikogram::Ps.validate) for the named language-level profiles and maps
    # its lens_core diagnostics into Claricle's common issue model.
    class PostscriptProfiles
      # The lens's own profile ids, one per PostScript language level, in
      # level order. A plain `conform` passes no level at all, so the lens
      # resolves the target from the document's %%LanguageLevel header
      # (Level 3 when absent or outside 1..3); a named profile pins one.
      PROFILE_LEVELS = {
        "postscript-level-1": 1,
        "postscript-level-2": 2,
        "postscript-level-3": 3
      }.freeze

      # The lens's grammar requirement, reused for the one malformed-eps
      # case the lens itself never sees: a DOS EPS wrapper whose declared
      # PostScript range runs outside the file.
      GRAMMAR_CODE = "postscript.grammar.syntax"
      WRAPPER_MESSAGE = "EPS binary wrapper declares a PostScript range outside the file"

      private_constant :PROFILE_LEVELS, :GRAMMAR_CODE, :WRAPPER_MESSAGE

      def self.profiles = PROFILE_LEVELS.keys

      def self.report(image, profile: nil)
        level = profile && PROFILE_LEVELS.fetch(profile)
        lens = image.with_path { |path| lens_report(path, level) }
        return wrapper_report(image, level) if lens.nil?

        Models::Report.new(
          source_path: image.path,
          format: image.format.to_s,
          issues: lens.diagnostics.map { |diagnostic| issue(diagnostic) },
          profile: lens.profile.id,
          validator_version: ::Eikogram::Ps::VERSION
        )
      end

      # A DOS/Windows binary-preview EPS carries its PostScript program at a
      # declared offset/length; validating the whole container would read the
      # binary preview and trailing bytes as syntax. Returns nil when the
      # wrapper's declared range is outside the file.
      def self.lens_report(path, level)
        head = File.binread(path, EpsBinary::HEADER_BYTES)
        return ::Eikogram::Ps.validate_file(path, level: level) unless EpsBinary.wrapped?(head)

        range = EpsBinary.postscript_range(head, File.size(path))
        range && ::Eikogram::Ps.validate(section(path, range), level: level)
      end
      private_class_method :lens_report

      def self.section(path, range)
        File.open(path, "rb") do |file|
          file.seek(range.first)
          file.read(range.last)
        end
      end
      private_class_method :section

      # Mirrors the lens's own profile naming for a grammar failure with an
      # unresolved level: Level 3 is the lens's fallback wherever
      # %%LanguageLevel is absent or unreadable.
      def self.wrapper_report(image, level)
        Models::Report.new(
          source_path: image.path,
          format: image.format.to_s,
          issues: [Models::Issue.new(severity: "error", code: GRAMMAR_CODE,
                                     message: WRAPPER_MESSAGE, location: nil)],
          profile: "postscript-level-#{level || 3}",
          validator_version: ::Eikogram::Ps::VERSION
        )
      end
      private_class_method :wrapper_report

      # Grammar findings carry line, column and byte offset in `context`;
      # level and unknown-name findings carry none, so their location stays
      # nil rather than an all-nil Location.
      def self.issue(diagnostic)
        Models::Issue.new(
          severity: diagnostic.severity,
          code: diagnostic.requirement_id,
          message: diagnostic.message,
          location: location(diagnostic.context)
        )
      end
      private_class_method :issue

      def self.location(context)
        line = context["line"]
        column = context["column"]
        offset = context["offset"]
        return nil if line.nil? && column.nil? && offset.nil?

        Models::Location.new(line: line, column: column, byte_offset: offset)
      end
      private_class_method :location
    end

    private_constant :PostscriptProfiles
  end
end
