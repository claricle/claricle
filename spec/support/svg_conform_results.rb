# frozen_string_literal: true

require "eikogram/svg/conform"

# Real svg_conform objects for the mapper specs. Measured over every svg
# fixture under every profile (svg_conform 0.2.2), real input only ever
# produces `errors` issues with (severity, type) of (:error, :error),
# (nil, :error) and (:info, :error): nothing fills `warnings`,
# `validity_errors` or `infos`, no issue carries a position, and no type is
# new. The rows real input cannot reach are built from the gem's own
# classes here. Not self-installing: the file that wants these includes the
# module.
module SvgConformResults
  Position = Struct.new(:line, :column)
  # `ValidationResult#initialize` reads all five, `infos` included since
  # 0.2.13, so a context without that member cannot build a result.
  Context = Struct.new(:errors, :warnings, :validity_errors, :infos, :reference_manifest, :coverage_tally)

  def svg_issue(type, id, severity: nil, line: nil, column: nil)
    Eikogram::Svg::Conform::Errors::ValidationIssue.new(
      type: type, rule: nil, node: Position.new(line, column),
      message: "#{id} said so", requirement_id: id, severity: severity
    )
  end

  def svg_result(errors: [], warnings: [], validity_errors: [], infos: [])
    Eikogram::Svg::Conform::ValidationResult.new(
      nil, nil, Context.new(errors, warnings, validity_errors, infos, nil, nil)
    )
  end

  # A real Validator whose only difference is the canned result.
  def svg_validator_returning(result)
    Class.new(Eikogram::Svg::Conform::Validator) do
      define_method(:validate_file) { |_path, **_options| result }
    end.new
  end
end
