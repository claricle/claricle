# frozen_string_literal: true

require "zlib"
require "eikogram-pdf"

require_relative "../../support/pdf_builder"
require_relative "../../support/pdf_objstm_builder"

# The PDF handler used to be bounded in TIME only. A ~190 KB file whose
# object stream inflates to ~200 MB built that whole string inside the
# five-second deadline (measured: +190.8 MB allocated before the timeout
# fired), so the memory was spent anyway.
#
# `MAX_DECOMPRESSED_BYTES` is the explicit memory bound: every Document
# this handler opens carries `filter.max_decoded_bytes` pinned to it, the
# delegate's bounded FlateDecode inflate raises `FilterError` the moment a
# stream would pass it, and the handler reports that as the typed
# `pdf.decompression_bound_exceeded` failure instead of a generic
# "structure could not be read".
#
# Kept apart from `pdf_spec.rb` for the same reason
# `png_decompression_bound_spec.rb` is apart from `png_spec.rb`: a
# resource-safety boundary with its own fixture builders, not metadata
# reading. All fixtures here are real PDF bytes built from `Zlib` and the
# shared PDF builders -- no doubles.
RSpec.describe "Claricle PDF handler's decompression bound" do
  def pdf_class
    Claricle.const_get(:Handlers).const_get(:Pdf)
  end

  def max_decompressed_bytes
    pdf_class.const_get(:MAX_DECOMPRESSED_BYTES)
  end

  def deadline_seconds
    pdf_class.const_get(:DEADLINE_SECONDS)
  end

  def inspect_pdf(path)
    pdf_class.new.inspection(Claricle::Image.new(format: :pdf, path: path))
  end

  # The delegate eagerly loads its PDF type definitions on the first
  # Document constructed in a process (measured ~47 MB, one-time and
  # input-independent). Pay that before measuring allocation so the
  # measurement covers the input-controlled work only.
  def warm_delegate
    inspect_pdf(PdfObjstmBuilder.path)
  end

  # Compresses +prefix + filler + suffix+ without ever holding the inflated
  # payload in memory. The filler is one repeated byte, so hundreds of
  # megabytes of decoded stream compress to a few hundred kilobytes -- the
  # property that makes the bomb possible.
  def deflated_payload(prefix:, filler_bytes:, suffix:)
    deflater = Zlib::Deflate.new(Zlib::BEST_SPEED)
    compressed = +"".b
    compressed << deflater.deflate(prefix, Zlib::NO_FLUSH)
    deflate_filler(deflater, compressed, filler_bytes)
    compressed << deflater.deflate(suffix, Zlib::FINISH)
    deflater.close
    compressed
  end

  def deflate_filler(deflater, compressed, filler_bytes)
    chunk = "A" * (1024 * 1024)
    remaining = filler_bytes
    while remaining.positive?
      piece = [remaining, chunk.bytesize].min
      compressed << deflater.deflate(chunk.byteslice(0, piece), Zlib::NO_FLUSH)
      remaining -= piece
    end
  end

  # A minimal PDF 1.5 document whose Object Stream (oid 4) holds compressed
  # object 1 (the Catalog), with +compressed+ as its FlateDecode payload.
  # Object 1 is marked compressed in the xref stream, so structure_gate
  # resolves it through the handler's own ObjStm header read -- where the
  # unbounded decode used to happen.
  def objstm_pdf(compressed:, first:)
    header = PdfObjstmBuilder::HEADER
    objstm_at = header.bytesize
    objstm = objstm_object(compressed, first)
    xref_at = objstm_at + objstm.bytesize
    xref = objstm_xref(objstm_at, xref_at)

    PdfBuilder.write("#{header}#{objstm}#{xref}startxref\n#{xref_at}\n%%EOF\n".b,
                     name: "objstm")
  end

  def objstm_object(compressed, first)
    "4 0 obj\n<< /Type /ObjStm /N 1 /First #{first} " \
      "/Length #{compressed.bytesize} /Filter /FlateDecode >>\n" \
      "stream\n#{compressed}\nendstream\nendobj\n"
  end

  def objstm_xref(objstm_at, xref_at)
    rows = [[0, 0, 65_535], [2, 4, 0], [0, 0, 0], [0, 0, 0],
            [1, objstm_at, 0], [1, xref_at, 0]]
           .map { |entry| PdfObjstmBuilder.pack(entry, [1, 4, 2]) }.join
    xref_data = Zlib::Deflate.deflate(rows, Zlib::BEST_SPEED)
    "5 0 obj\n<< /Type /XRef /Size 6 /W [1 4 2] /Root 1 0 R " \
      "/Filter /FlateDecode /Length #{xref_data.bytesize} >>\n" \
      "stream\n#{xref_data}\nendstream\nendobj\n"
  end

  # A crafted object-stream PDF whose one compressed object is a Catalog
  # padded with filler so the stream inflates to +decoded_bytes+ bytes.
  def objstm_bomb_pdf(decoded_bytes:)
    header_part = "1 0 "
    value_prefix = "<< /Type /Catalog /Pages 2 0 R /Pad ("
    value_suffix = ") >>"
    prefix = header_part + value_prefix
    filler = decoded_bytes - prefix.bytesize - value_suffix.bytesize
    raise ArgumentError, "decoded_bytes too small" if filler.negative?

    compressed = deflated_payload(prefix: prefix, filler_bytes: filler, suffix: value_suffix)
    objstm_pdf(compressed: compressed, first: header_part.bytesize)
  end

  # A PDF whose XRef STREAM at startxref inflates to +decoded_bytes+, so
  # the delegate's own `Document.open` (which decodes the xref stream before
  # the handler sees a document) is what hits the bound.
  def xref_stream_bomb_pdf(decoded_bytes:)
    header = PdfObjstmBuilder::HEADER
    compressed = deflated_payload(prefix: "A", filler_bytes: decoded_bytes - 1, suffix: "")
    obj_at = header.bytesize
    obj = "5 0 obj\n<< /Type /XRef /Size 1 /W [1 0 0] /Root 1 0 R " \
          "/Filter /FlateDecode /Length #{compressed.bytesize} >>\n" \
          "stream\n#{compressed}\nendstream\nendobj\n"

    PdfBuilder.write("#{header}#{obj}startxref\n#{obj_at}\n%%EOF\n".b, name: "xref-bomb")
  end

  # Runs the block with GC disabled and returns `[result, allocated_bytes]`,
  # where `allocated_bytes` is the GC's own count of memory requested from
  # the allocator inside it (Ruby tracks large String bodies there). A
  # bounded inflate refuses at MAX_DECOMPRESSED_BYTES; an unbounded one
  # would show the full inflated size.
  def measure_allocation
    GC.start
    GC.disable
    before = GC.stat(:malloc_increase_bytes)
    result = yield
    [result, GC.stat(:malloc_increase_bytes) - before]
  ensure
    GC.enable
  end

  it "refuses an object stream that inflates past the ceiling, with a typed failure" do
    warm_delegate
    path = objstm_bomb_pdf(decoded_bytes: 200 * 1024 * 1024)

    cpu_before = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    inspection, allocated = measure_allocation { inspect_pdf(path) }
    cpu_elapsed = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu_before

    expect(inspection.parse_status).to eq("failed")
    expect(inspection.meta).to be_nil
    expect(inspection.issues).to contain_exactly(
      have_attributes(
        severity: "error", code: "pdf.decompression_bound_exceeded",
        message: a_string_including(max_decompressed_bytes.to_s)
      )
    )
    # The bound fires inside the delegate's bounded inflate, well before
    # the five-second deadline (measured in CPU time, not wall clock, so
    # a loaded machine cannot make this flaky).
    expect(cpu_elapsed).to be < deadline_seconds
    # A 200 MB inflation would allocate at least 200 MB; the bounded
    # inflate stops at the 16 MiB ceiling. (Measured: ~51 MB for one
    # decode, because the surviving `decoded` String grows by doubling and
    # Ruby charges every intermediate buffer plus the 16 KiB chunks.)
    expect(allocated).to be < max_decompressed_bytes * 4
  end

  it "refuses an xref stream that inflates past the ceiling while the document opens" do
    warm_delegate
    path = xref_stream_bomb_pdf(decoded_bytes: max_decompressed_bytes * 2)

    inspection, allocated = measure_allocation { inspect_pdf(path) }

    expect(inspection.parse_status).to eq("failed")
    expect(inspection.issues).to contain_exactly(
      have_attributes(code: "pdf.decompression_bound_exceeded")
    )
    expect(allocated).to be < max_decompressed_bytes * 4
  end

  it "still inspects a normal PDF 1.5 document with an object stream correctly" do
    inspection = inspect_pdf(PdfObjstmBuilder.path)

    expect(inspection.parse_status).to eq("ok")
    expect(inspection.meta).to eq("version" => "1.5", "pages" => 1)
    expect(inspection.issues).to be_empty
  end

  # A corrupt Flate stream is a structural fault, not a memory-bound
  # refusal; it must not be misreported as one.
  it "does not report a corrupt Flate stream as a decompression-bound refusal" do
    path = objstm_pdf(compressed: "not valid zlib data at all", first: 4)

    codes = inspect_pdf(path).issues.map(&:code)
    expect(codes).not_to include("pdf.decompression_bound_exceeded")
    expect(codes).to include("pdf.structure_unreadable")
  end
end
