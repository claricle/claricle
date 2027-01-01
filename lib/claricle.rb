# frozen_string_literal: true

require "thor"
require_relative "claricle/version"
require_relative "claricle/errors"
require_relative "claricle/core_call"
require_relative "claricle/models/location"
require_relative "claricle/models/issue"
require_relative "claricle/models/report"
require_relative "claricle/models/inspection"
require_relative "claricle/lossiness"
require_relative "claricle/models/conversion"
require_relative "claricle/models/batch_item"
require_relative "claricle/models/format_capability"
require_relative "claricle/models/repair"
require_relative "claricle/fault"
require_relative "claricle/batch"
require_relative "claricle/writer"
require_relative "claricle/native"
require_relative "claricle/hub_conversion"
require_relative "claricle/registry"
require_relative "claricle/conformance_options"
require_relative "claricle/detector"
require_relative "claricle/image"
require_relative "claricle/cli"
require_relative "claricle/png_options"
require_relative "claricle/png_render"
require_relative "claricle/convert"
require_relative "claricle/publish"
require_relative "claricle/repair"

module Claricle
  # Per-Ractor state, and the record of which state is shared instead:
  # see {Claricle::Context}. Loaded with the entry point because the
  # backends reach their slots on their first call, from any Ractor.
  autoload :Context, "claricle/context"
  const_get(:Context)

  # Verifiable conversion receipts: loaded on first use, so a caller that
  # never asks for one pays nothing for its model (and never needs OpenSSL).
  autoload :Receipt, "claricle/receipt"

  # The Vectory::ImageResize algorithm, now Eikogram::Svg::ImageResize:
  # loaded on first use, so the SVG model is not pulled in for a caller
  # that never resizes an SVG node.
  autoload :ImageResize, "claricle/image_resize"

  # The formats currently available in this process: every loaded handler's
  # declared format, plus the hub-only formats when the native hub lane is
  # loadable (`Claricle::Registry.formats`).
  def self.formats = Registry.formats

  # Resizes an SVG node in place -- the Vectory::ImageResize algorithm,
  # delegated to Eikogram::Svg.image_resize. `img` is a node that answers
  # `name`, `[]` and `[]=` (an XML element); `path` is the image file whose
  # detected size fills in missing dimensions; `maxheight` and `maxwidth`
  # bound the result.
  def self.image_resize(img, path, maxheight, maxwidth)
    Compat.require_delegate("eikogram/svg")
    Eikogram::Svg.image_resize(img, path, maxheight, maxwidth)
  end

  # Detects the format of `source`, a String of image content or an IO.
  #
  # An IO is read from wherever it is currently positioned -- it is never
  # rewound, so a caller who has already consumed part of it gets a
  # verdict on the remainder. Bytes are pulled in incrementally and
  # classification is retried after each read, so a short, conclusive
  # image (its signature or root tag already present) returns without
  # waiting for more. Plain PostScript and EPSF are the exception: a byte
  # that hasn't arrived yet can still turn one into the other, so that
  # verdict waits for the probe bound -- the largest amount any detector
  # probe consults -- or end of stream. A binary-preview EPS has its own
  # conclusive magic and returns immediately. A source that stays open
  # and never supplies enough to decide blocks until one of those is
  # reached; content beyond the bound is left unread on the IO rather
  # than buffered. It should be in binary mode; newline translation
  # would corrupt the signatures this matches on. Pass a path to
  # `Image.from_path` to stream from a file instead of buffering.
  def self.detect(source)
    Detector.detect(source.respond_to?(:read) ? accumulate(source) : source)
  end

  # Grows `buffer` by reading from `source` a chunk at a time, stopping
  # as soon as the buffer classifies, hits the probe bound, or the
  # source ends -- so a complete short image on a stream that never
  # closes doesn't wait for bytes nothing needs.
  def self.accumulate(source)
    buffer = "".b
    loop do
      return buffer if conclusive?(buffer) || buffer.bytesize >= Detector::MAX_PROBE_BYTES

      begin
        buffer << source.readpartial(Detector::MAX_PROBE_BYTES - buffer.bytesize)
      rescue EOFError
        return buffer
      end
    end
  end

  def self.conclusive?(buffer)
    return true if EpsBinary.wrapped?(buffer)

    format = Detector.detect(buffer)
    # A plain PostScript verdict is provisional until the underlying line
    # scan is certain: a byte that hasn't arrived yet can still flip EPSF
    # from a trusted match to a disqualified one, so this loop must not
    # settle for less than a real end of stream or the probe bound.
    !%i[ps eps].include?(format)
  rescue UnknownFormat
    false
  end

  # Does everything named here conform? Exactly one of a positional path or
  # `pattern:` -- issue #1's own examples use both shapes.
  #
  # A predicate answers about conformance and raises about everything else.
  # A nonconformant file is `false`; an unknown format, an unsupported one,
  # a missing file or a delegate crash raises, out of the batch shape too,
  # so an operational failure never reads as a verdict.
  #
  # Both shapes reach the same expansion, so a positional means here exactly
  # what it means on the command line: a literal path when it names a file,
  # and a glob otherwise.
  def self.conform?(path = nil, pattern: nil, strict: false, profile: nil, level: nil)
    raise InvocationError, "give exactly one of a path or pattern" unless path.nil? ^ pattern.nil?

    profile, level = ConformanceOptions.normalize(profile, level)
    result = conformance_batch(*[path].compact, pattern: pattern,
                                                strict: strict, profile: profile, level: level)
    raise result.highest_error if result.highest_error

    result.exit_code.zero?
  end

  def self.conformance_report(path, profile: nil, level: nil)
    profile, level = ConformanceOptions.normalize(profile, level)
    Image.from_path(path).conformance_report(profile: profile, level: level)
  end

  # A batch predicate loses information, so a caller can have the whole
  # result instead: ordered per-file outcomes plus the aggregate status,
  # which is what the command prints. Takes the command's own argument
  # shape -- files, a pattern, or both -- so the two cannot drift about
  # what conformance means.
  def self.conformance_batch(*paths, pattern: nil, strict: false, profile: nil, level: nil)
    # Checked eagerly here, before the batch runs, so a profile no format
    # defines is one invocation error about the call and never a row in a
    # report -- `conformance_report` checks it again per file, but only as a
    # no-op once this call has already passed.
    profile, level = ConformanceOptions.normalize(profile, level)
    Batch.run(paths, pattern: pattern,
                     classify: ->(report) { conformant?(report, strict: strict) ? 0 : 1 }) do |file|
      conformance_report(file, profile: profile, level: level)
    end
  end

  # Any error means no; a warning alone means suspicious, which passes
  # unless the caller asked for strict; info never downgrades anything.
  def self.conformant?(report, strict:)
    strict ? report.valid == :yes : report.valid != :no
  end

  # A batch predicate loses information, so a caller can have the whole
  # result instead: ordered per-file outcomes plus the aggregate status.
  # Same argument shape as `conformance_batch` (paths, pattern:), plus
  # `to:`/`output:`/`force:` for the target and the write lifecycle, so
  # the CLI command and the Ruby API cannot drift about what "which files"
  # or "where to" mean.
  #
  # The whole destination set is preflighted -- collision, overwrite,
  # case-fold aliasing -- BEFORE any file is converted. That is why this
  # resolves the expanded file list and every destination up front, rather
  # than letting `Batch.run` derive them one file at a time the way
  # `conformance_batch` does.
  #
  # Target resolution runs before the single-source check below, so a
  # `--to`/`--output` mismatch is reported even when the source count is
  # also wrong -- the more specific problem surfaces first rather than
  # being masked by the more generic one.
  # `receipt:` writes a verifiable conversion receipt alongside the output
  # (`true` means `<output>.receipt.json`; a path names the file), so the
  # receipt destination joins the same preflight and write lifecycle as the
  # output. It takes a single source, like `output:`. `issued_at:` and
  # `sign_key:` are only meaningful with `receipt:`.
  def self.convert_batch(*paths, to: nil, output: nil, force: false, pattern: nil, # rubocop:disable Metrics/ParameterLists
                         receipt: nil, issued_at: nil, sign_key: nil, png_options: nil)
    files = Batch.expand(paths, pattern)
    target = resolved_convert_target(to: to, output: output)
    refuse_convert_options(files, output, receipt, issued_at, sign_key)
    png_keywords = PngOptions.build(png_options, target: target)
    destinations = files.to_h { |file| [file, convert_destination(file, target: target, output: output)] }
    receipts = receipt_writes(files, destinations, receipt: receipt, issued_at: issued_at, sign_key: sign_key)
    writer = Writer.new(destinations.values + receipts.values.map(&:destination), sources: files, force: force)

    # `classify` always answers 0: the block below either returns a
    # `Models::Conversion` normally, or raises, which Batch's own per-file
    # rescue already turns into a failed item with its own exit code. There
    # is no success/failure distinction left for `classify` to make --
    # unlike `Report#valid`, a completed conversion has no verdict to grade.
    #
    # `run_files`, not `run`: `files` is already the expanded list built
    # above for the destination preflight. `run` would expand it a SECOND
    # time -- redundant stat/realpath work on every file, and a real gap:
    # a file removed between the two expansions would silently drop out of
    # the second one with no error, even though a destination was already
    # preflighted for it.
    run_convert_batch(files, target: target, destinations: destinations,
                             writer: writer, receipts: receipts, png_keywords: png_keywords)
  end

  # `--to` wins outright when given, once it does not conflict with a
  # recognised `--output` extension. `--output` alone must name a
  # recognised extension to infer from; `--output -` alone cannot, since
  # stdout has no extension.
  #
  # `--to` is case-folded to the registry's own spelling (`Registry.formats`
  # is always lowercase symbols) so `--to SVG` and `--to svg` resolve
  # identically -- unfolded, `--to SVG --output copy.svg` reported a false
  # "conflicts with --output" (the two sides compared `:SVG` against the
  # inferred `:svg`), a same-format `--to SVG` on an already-SVG source
  # skipped the guard below entirely, and the derived destination for a
  # bare `--to SVG` carried the wrong-cased extension.
  def self.resolved_convert_target(to:, output:)
    # `if to` alone treats an explicit `--to ""` as given: truthy, but
    # `to.to_s.downcase.to_sym` then builds the bogus target `:""`, which
    # went on to derive a destination with no extension and a garbled
    # "not supported for convert to :\"\"" message instead of the clean
    # invocation error below. `--to ""` and no `--to` at all mean the same
    # thing -- there is no target -- so both take this branch.
    return resolved_to_target(to, output) if to && !to.to_s.empty?
    if output == Writer::STDOUT_DESTINATION
      raise InvocationError, "--output - needs --to; there is no extension to infer from"
    end
    raise InvocationError, "give --to, or an --output with a recognised format extension" if output.nil?

    convert_extension_format(output) ||
      raise(InvocationError, "--output #{output.inspect} has no recognised format extension; give --to")
  end

  def self.resolved_to_target(to, output)
    target = to.to_s.downcase.to_sym
    raise InvocationError, "unknown format #{to.to_s.inspect} for --to" unless Registry.formats.include?(target)

    check_to_output_conflict(target, output)
    target
  end

  # A conflict, not a preference: one silently winning over the other would
  # surprise whichever the caller meant. `output:` naming stdout or an
  # unrecognised extension carries no claim about the target, so there is
  # nothing for `--to` to conflict with in either case. `target` arrives
  # already case-folded from `resolved_convert_target`.
  def self.check_to_output_conflict(target, output)
    return if output.nil? || output == Writer::STDOUT_DESTINATION

    inferred = convert_extension_format(output)
    return if inferred.nil? || inferred == target

    raise InvocationError, "--to #{target} conflicts with --output #{output} (looks like #{inferred})"
  end

  # The canonical extension for a target is the format symbol itself --
  # there is no central extension table, only `Registry.formats`.
  def self.convert_extension_format(name)
    ext = File.extname(name.to_s).delete_prefix(".").downcase
    return nil if ext.empty?

    format = ext.to_sym
    Registry.formats.include?(format) ? format : nil
  end

  # The issue's own example: `convert("diagram.emf", to: :svg)` writes
  # `diagram.svg` -- the source's own name, the target's extension,
  # alongside the source.
  def self.convert_destination(file, target:, output:)
    return output if output

    File.join(File.dirname(file), "#{File.basename(file, ".*")}.#{target}")
  end

  private_class_method :accumulate, :conclusive?, :conformant?,
                       :resolved_convert_target, :resolved_to_target,
                       :check_to_output_conflict, :convert_extension_format, :convert_destination
end
