# frozen_string_literal: true

module Claricle
  # Validates and deterministically repairs one file. The operation is
  # available for SVG only; every other format raises UnsupportedFormat
  # naming :repair (exit code 3).
  #
  # `output:` is optional: without it the result is returned and nothing is
  # written. With it, the repaired bytes are written through the same
  # Writer preflight (atomic publish, collision and --force rules) as
  # convert, and only when the re-validated result has no remaining errors.
  # The original file is never modified.
  def self.repair(path, output: nil, profile: nil, force: false)
    files = Batch.expand([path], nil)
    raise InvocationError, "repair takes a single source; #{files.length} files matched" if files.length > 1

    file = files.first
    image = repair_image(file)
    result = image.repair(profile: profile)
    return result if output.nil?
    return result if result.valid == "no"

    writer = Writer.new([output], sources: [file], force: force)
    result.with_output_path(writer.write(result.output, to: output))
  end

  # Repair also accepts an SVG the detector rejected only because its root
  # lacks the SVG namespace declaration (the commonest agent-generated
  # shape): a root element named svg is enough to reach the repair pass,
  # which adds the declaration deterministically. Everything else keeps
  # the detector's own UnknownFormat.
  def self.repair_image(file)
    Image.from_path(file)
  rescue UnknownFormat
    bytes = File.binread(file)
    raise unless SvgRepair.svg_candidate?(bytes)

    Image.from_content(bytes, format: :svg)
  end

  private_class_method :repair_image
end
