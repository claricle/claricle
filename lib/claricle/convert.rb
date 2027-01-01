# frozen_string_literal: true

module Claricle
  # One file in, the one `Models::Conversion` out. The same code path as
  # `convert_batch`, so the write lifecycle, collision and overwrite rules
  # cannot differ; the only change is the failure shape. A batch collects
  # a per-file failure into its result, but with one file there is nothing
  # to carry it past, so the real exception is raised, as `conform?` does.
  #
  # `path` is one file, never a pattern: a name that matches several files
  # is refused before anything is converted.
  #
  # `receipt:` (true for `<output>.receipt.json`, or a path), `issued_at:`
  # and `sign_key:` are forwarded to `convert_batch`, so the receipt goes
  # through the same write lifecycle as the converted output.
  def self.convert(path, to: nil, output: nil, force: false, receipt: nil, # rubocop:disable Metrics/ParameterLists
                   issued_at: nil, sign_key: nil, png_options: nil)
    files = Batch.expand([path], nil)
    raise InvocationError, "convert takes a single source; #{files.length} files matched" if files.length > 1

    result = convert_batch(files.first, to: to, output: output, force: force,
                                        receipt: receipt, issued_at: issued_at, sign_key: sign_key,
                                        png_options: png_options)
    raise result.highest_error if result.highest_error

    result.items.first.result
  end

  # The receipt options for one converted file: where the receipt goes and
  # the caller-supplied timestamp and signing key. Bundled so the per-file
  # helpers stay within a readable keyword shape.
  ReceiptWrite = Data.define(:destination, :issued_at, :sign_key)
  private_constant :ReceiptWrite

  def self.run_convert_batch(files, target:, destinations:, writer:, receipts:,
                             png_keywords: nil) # rubocop:disable Metrics/ParameterLists
    Batch.run_files(files, classify: ->(_result) { 0 }) do |file|
      convert_one(file, target: target, destination: destinations.fetch(file),
                        writer: writer, receipt: receipts[file], png_keywords: png_keywords)
    end
  end

  def self.convert_one(file, target:, destination:, writer:, receipt: nil,
                       png_keywords: nil) # rubocop:disable Metrics/ParameterLists
    image = Image.from_path(file)
    raise InvocationError, "#{file} is already #{target}; nothing to convert to" if image.format == target

    # See `Models::Conversion#with_output_path` for why a second instance
    # is built here rather than the handler's own carrying the real path.
    conversion = convert_content(image, target, png_keywords)
    conversion = conversion.with_output_path(writer.write(conversion.content, to: destination))
    write_receipt(writer, image, conversion, file, receipt) if receipt
    conversion
  end

  # PNG render options take the renderer path; every other conversion --
  # and a PNG conversion with no options -- keeps its existing path exactly.
  def self.convert_content(image, target, png_keywords)
    return PngRender.render(image, png_keywords) if png_keywords

    image.convert(to: target)
  end

  # Built after the output bytes exist and only on the success path, so a
  # conversion that raises leaves no receipt (and no output) behind. The
  # receipt joins the same Writer, so it is published with the same
  # atomicity and --force rules the output follows.
  def self.write_receipt(writer, image, conversion, file, receipt)
    document = build_receipt(image, conversion, file, receipt.issued_at)
    publish_receipt(writer, document, receipt)
  end

  # Signs the receipt when a key was supplied, then publishes it through
  # the Writer. Shared by convert and repair so both join the same
  # preflight, atomicity and --force rules as their output.
  def self.publish_receipt(writer, document, receipt)
    document = document.sign(receipt.sign_key) if receipt.sign_key
    writer.write(document.to_json, to: receipt.destination)
  end

  def self.build_receipt(image, conversion, file, issued_at)
    Receipt.build(source_format: image.format, source_bytes: image.content,
                  target_format: conversion.target_format, target_bytes: conversion.content,
                  lossiness: conversion.lossiness, loss: conversion.loss,
                  source_path: file, issued_at: issued_at)
  end

  def self.refuse_convert_options(files, output, receipt, issued_at, sign_key)
    refuse_single_source(files, "output") if output && files.length > 1
    refuse_single_source(files, "receipt") if receipt && files.length > 1
    refuse_receipt_options(receipt, issued_at, sign_key)
  end

  def self.refuse_single_source(files, flag)
    raise InvocationError, "--#{flag} takes a single source; #{files.length} files matched"
  end

  def self.refuse_receipt_options(receipt, issued_at, sign_key)
    raise InvocationError, "--issued-at needs --receipt" if issued_at && !receipt
    raise InvocationError, "--sign-key needs --receipt" if sign_key && !receipt
  end

  def self.receipt_writes(files, destinations, receipt:, issued_at:, sign_key:)
    return {} unless receipt

    files.to_h do |file|
      [file, ReceiptWrite.new(destination: receipt_destination(destinations.fetch(file), receipt),
                              issued_at: issued_at, sign_key: sign_key)]
    end
  end

  def self.receipt_destination(destination, receipt)
    return "#{destination}.receipt.json" if receipt == true && destination != Writer::STDOUT_DESTINATION
    raise InvocationError, "--receipt needs an explicit file when --output is -" if receipt == true

    receipt_path(receipt)
  end

  def self.receipt_path(receipt)
    name = File.path(receipt)
    raise InvocationError, "receipt path is empty" if name.empty?
    raise InvocationError, "receipt path cannot be -" if name == Writer::STDOUT_DESTINATION

    name
  rescue TypeError
    raise InvocationError, "receipt path must be a String or Pathname"
  end

  private_class_method :run_convert_batch, :convert_one, :convert_content, :write_receipt,
                       :publish_receipt, :build_receipt, :refuse_convert_options,
                       :refuse_single_source, :refuse_receipt_options, :receipt_writes,
                       :receipt_destination, :receipt_path
end
