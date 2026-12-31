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
  #
  # `receipt:` (true for `<output>.receipt.json`, or a path), `issued_at:`
  # and `sign_key:` mirror convert: the receipt joins the output's Writer
  # preflight and atomic publish lifecycle, and is written only when the
  # repaired bytes are actually written. A repair that leaves errors, or
  # raises, leaves neither output nor receipt behind.
  def self.repair(path, output: nil, profile: nil, force: false, receipt: nil, # rubocop:disable Metrics/ParameterLists
                  issued_at: nil, sign_key: nil)
    files = Batch.expand([path], nil)
    raise InvocationError, "repair takes a single source; #{files.length} files matched" if files.length > 1

    file = files.first
    receipt_write = repair_receipt_write(output, receipt, issued_at, sign_key)
    image = repair_image(file)
    result = image.repair(profile: profile)
    return result if output.nil? || result.valid == "no"

    write_repaired(image, result, file, output, force, receipt_write)
  end

  # Writes the repaired bytes, then the receipt through the same Writer when
  # one was asked for. The receipt destination was already included in the
  # Writer's destinations, so its collisions and overwrite rules were
  # checked with the output before either file was published.
  def self.write_repaired(image, result, file, output, force, receipt_write) # rubocop:disable Metrics/ParameterLists
    destinations = [output]
    destinations << receipt_write.destination if receipt_write
    writer = Writer.new(destinations, sources: [file], force: force)
    written = result.with_output_path(writer.write(result.output, to: output))
    publish_repair_receipt(writer, image, result, file, receipt_write) if receipt_write
    written
  end

  # Validates the receipt options with convert's own rules and resolves the
  # receipt destination before any repair work runs. A receipt is only
  # meaningful alongside a written output, so it is refused without one.
  def self.repair_receipt_write(output, receipt, issued_at, sign_key)
    refuse_receipt_options(receipt, issued_at, sign_key)
    return nil unless receipt
    raise InvocationError, "--receipt needs --output" if output.nil?

    ReceiptWrite.new(destination: receipt_destination(output, receipt),
                     issued_at: issued_at, sign_key: sign_key)
  end

  # A repair receipt uses the unchanged claricle.receipt v1 model: same
  # format in and out (svg) and a faithful repair, recorded as `lossless`
  # with an empty loss list. Source bytes are the original input, target
  # bytes the repaired output that was just written.
  def self.publish_repair_receipt(writer, image, result, file, receipt)
    document = Receipt.build(source_format: image.format, source_bytes: image.content,
                             target_format: result.format, target_bytes: result.output,
                             lossiness: "lossless", loss: [],
                             source_path: file, issued_at: receipt.issued_at)
    publish_receipt(writer, document, receipt)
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

  private_class_method :repair_image, :write_repaired, :repair_receipt_write,
                       :publish_repair_receipt
end
