# frozen_string_literal: true

require "fileutils"
require "json"
require "timeout"

# Many examples below name `Eikogram::Pdf::...` in their own body, as a
# precondition, before any inspection has triggered the handler's lazy
# `require "eikogram-pdf"`. Without this they pass only when some earlier
# example happened to load it, so running one alone -- which
# `spec_helper.rb`'s `--only-failures` makes the normal workflow -- or
# running under `--order random` failed spuriously.
#
# No count here on purpose: it would go stale the next time one is
# added, and this file has already carried three stale ones.
#
# This cannot mask the lazy-load guarantee. That guarantee is pinned in
# `registry_spec.rb` by a bare SUBPROCESS, where this process's requires
# do not reach. Do not "fix" this line back out.
require "eikogram-pdf"

require_relative "../../support/pdf_builder"
require_relative "../../support/pdf_objstm_builder"

RSpec.describe "Claricle PDF handler" do
  let(:handler) { Claricle.const_get(:Handlers).const_get(:Pdf).new }

  def image_for(path)
    Claricle::Image.from_path(path)
  end

  describe "conformance_report" do
    describe "named profiles" do
      let(:path) do
        resourced = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> >>"
        PdfBuilder.path(name: "profile", objects: [[1, 0, PdfBuilder::CATALOG],
                                                   [2, 0, PdfBuilder::PAGES], [3, 0, resourced]])
      end

      it "maps the lens diagnostics and records the profile that ran" do
        report = image_for(path).conformance_report(profile: :pdf_a, level: :a1b)

        expect(report).to have_attributes(profile: "pdf_a", validator_version: Eikogram::Pdf::VERSION, valid: :no)
        expect(report.issues).to include(
          have_attributes(
            severity: "error", code: "pdf.6.1-2",
            message: "PDF/A requires /Catalog/Metadata XMP stream",
            location: have_attributes(node_path: "Catalog")
          )
        )
      end

      it "runs structural validation before a named profile" do
        allow(Eikogram::Pdf::Validator).to receive(:validate).and_return(["structurally broken"])
        expect(Eikogram::Pdf::Conformance::Pdf2AF).not_to receive(:validate)

        report = image_for(path).conformance_report(profile: :pdf_2_af)

        expect(report.issues).to contain_exactly(
          have_attributes(code: "PDF_STRUCTURE", message: "structurally broken")
        )
      end

      it "declares every supported PDF profile" do
        expect(handler.class.supported_profiles).to eq(
          %i[pdf_a pdf_ua pdf_x pdf_vt pades ltv pdf_2_af tagged_pdf]
        )
      end

      it "dispatches every declared profile" do
        handler.class.supported_profiles.each do |profile|
          expect(image_for(path).conformance_report(profile: profile).profile).to eq(profile.to_s)
        end
      end

      it "maps the lowercase PAdES CLI level to pdfrb's level name" do
        expect(Eikogram::Pdf::Conformance::Pades).to receive(:validate)
          .with(an_instance_of(Eikogram::Pdf::Document), level: :"B-LTA").and_call_original

        image_for(path).conformance_report(profile: :pades, level: :"b-lta")
      end
    end

    # A structurally valid document -- catalog, one page under it, a
    # MediaBox and Resources on the page (Arlington requires both; the
    # builder's own page has no Resources) -- so neither check has
    # anything to say.
    #
    # `and_call_original` on top of the two value assertions: without it,
    # a handler that never calls `Validator.validate` at all (and simply
    # returns an empty issue list) would pass this example too -- the
    # empty-issues result is a symptom of "validate ran and found
    # nothing", not proof of it.
    it "reports a conformant PDF" do
      expect(Eikogram::Pdf::Validator).to receive(:validate).and_call_original
      resourced = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> >>"
      path = PdfBuilder.path(name: "valid", objects: [[1, 0, PdfBuilder::CATALOG],
                                                      [2, 0, PdfBuilder::PAGES], [3, 0, resourced]])
      report = image_for(path).conformance_report

      expect(report.valid).to eq(:yes)
      expect(report.issues).to eq([])
    end

    it "carries the image's own path and format" do
      path = PdfBuilder.path(name: "valid")
      report = image_for(path).conformance_report

      expect(report.source_path).to eq(path)
      expect(report.format).to eq("pdf")
    end

    # Measured against the installed pdfrb gem: a trailer with no /Root
    # makes `document.catalog` nil, and `Validator.check_pages` raises
    # `Eikogram::Pdf::Error` ("Document has no Catalog") reaching into
    # `Document::Pages#pages_root` before it ever returns an issue list.
    describe "a catalog-less document" do
      let(:report) do
        path = PdfBuilder.path(name: "catalog-less", trailer: "<< /Size 4 >>")
        image_for(path).conformance_report
      end

      it "is not conformant, rather than raising" do
        expect(report.valid).to eq(:no)
      end

      it "maps the raised Eikogram::Pdf::Error to a synthetic structure issue" do
        expect(report.issues).to contain_exactly(
          have_attributes(
            severity: "error", code: "PDF_STRUCTURE_UNREADABLE",
            message: "PDF structure could not be validated", location: nil
          )
        )
      end
    end

    # Found while dependency-contract-checking the allowlist against the
    # real gem: `Eikogram::Pdf::Error` has several subclasses (ParseError,
    # SyntaxError, MalformedPdfError, ...), and the allowlist rescues the
    # base class, so it catches all of them -- but only a real one proves
    # that generalisation is right rather than assumed. An xref entry
    # marked "in use" pointing at a byte offset with no object there, and
    # no "N G obj" anywhere else in the file either, sends
    # `ObjectReader#recover_parse` (reached from `check_catalog`'s own
    # `document.catalog` call, not `check_pages`) to raise
    # `Eikogram::Pdf::MalformedPdfError` -- a different class, and a different
    # call site, than the "no /Root at all" case above, and still an
    # ordinary `Eikogram::Pdf::Error` as far as this handler's rescue is
    # concerned.
    describe "a reference to an object the xref claims exists but cannot be found anywhere" do
      let(:report) do
        objects = [[1, 0, "<< /Type /Catalog /Pages 99 0 R >>"]]
        path = PdfBuilder.path(name: "unresolvable-anywhere", objects: objects,
                               trailer: "<< /Size 100 /Root 1 0 R >>", phantom_oids: [99])
        image_for(path).conformance_report
      end

      it "is not conformant, rather than raising" do
        expect(report.valid).to eq(:no)
      end

      it "maps the raised Eikogram::Pdf::MalformedPdfError to the same synthetic issue" do
        expect(report.issues).to contain_exactly(
          have_attributes(
            severity: "error", code: "PDF_STRUCTURE_UNREADABLE",
            message: "PDF structure could not be validated", location: nil
          )
        )
      end
    end

    # A /Pages reference to an object that does not exist. Measured:
    # `document.object(ref)` returns nil, `Document::Pages#walk` then
    # subscripts that nil directly, raising `NoMethodError: undefined
    # method '[]' for nil` -- not `Eikogram::Pdf::Error`. The allowlist has to
    # name this specific NoMethodError, scoped to the validate call, not
    # NoMethodError in general (03-conform.md).
    describe "a /Pages reference to a missing object" do
      let(:report) do
        objects = [[1, 0, "<< /Type /Catalog /Pages 99 0 R >>"],
                   [2, 0, PdfBuilder::PAGES], [3, 0, PdfBuilder::PAGE]]
        path = PdfBuilder.path(name: "missing-pages", objects: objects)
        image_for(path).conformance_report
      end

      it "is not conformant, rather than raising" do
        expect(report.valid).to eq(:no)
      end

      it "maps the raised NoMethodError to the same synthetic issue" do
        expect(report.issues).to contain_exactly(
          have_attributes(
            severity: "error", code: "PDF_STRUCTURE_UNREADABLE",
            message: "PDF structure could not be validated", location: nil
          )
        )
      end
    end

    # A dangling reference unrelated to the catalog/pages walk: pdfrb
    # does not raise for this, it returns an ordinary error string in
    # the array `Validator.validate` gives back.
    describe "a dangling unrelated reference" do
      let(:report) do
        page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 42 0 R >>"
        objects = [[1, 0, PdfBuilder::CATALOG], [2, 0, PdfBuilder::PAGES], [3, 0, page]]
        path = PdfBuilder.path(name: "dangling", objects: objects)
        image_for(path).conformance_report
      end

      it "is not conformant" do
        expect(report.valid).to eq(:no)
      end

      # The delegate's own string, verbatim, per 03-conform.md's mapping
      # table -- not re-worded, not re-coded per message.
      it "carries the delegate's own message as-is, with no location" do
        expect(report.issues).to contain_exactly(
          have_attributes(
            severity: "error", code: "PDF_STRUCTURE",
            message: "object 3 references 42 0 R (unresolved)", location: nil
          )
        )
      end
    end

    # Found by this handler's own adversarial pass, not named in
    # 03-conform.md's table: a /Pages node whose own /Kids cites itself
    # sends `Document::Pages#walk` into infinite recursion.
    # `SystemStackError` is not a `StandardError` subclass, so a bare
    # `rescue *MALFORMED_INPUT` misses it unless it is named explicitly.
    # Same reasoning the plan gives for EMF's truncation `FormatError`:
    # the delegate's reporting style is an exception, the user-visible
    # meaning is the same nonconformance a returned issue would carry.
    describe "a circular /Pages reference" do
      let(:report) do
        objects = [[1, 0, PdfBuilder::CATALOG],
                   [2, 0, "<< /Type /Pages /Kids [2 0 R] /Count 1 >>"]]
        path = PdfBuilder.path(
          name: "circular", objects: objects, trailer: "<< /Size 3 /Root 1 0 R >>"
        )
        image_for(path).conformance_report
      end

      it "is not conformant, rather than crashing the process" do
        expect(report.valid).to eq(:no)
      end

      it "maps the raised SystemStackError to the same synthetic issue" do
        expect(report.issues).to contain_exactly(
          have_attributes(
            severity: "error", code: "PDF_STRUCTURE_UNREADABLE",
            message: "PDF structure could not be validated", location: nil
          )
        )
      end
    end

    # The allowlist has to be narrow, or a real defect in this handler
    # would silently read as an ordinary nonconformant file (exit 1)
    # instead of the internal-error code (exit 4) that says something
    # needs fixing.
    it "does not rescue an exception off its malformed-input allowlist" do
      allow(Eikogram::Pdf::Validator).to receive(:validate).and_raise(RuntimeError, "boom")
      path = PdfBuilder.path(name: "valid")

      expect { image_for(path).conformance_report }.to raise_error(RuntimeError, "boom")
    end

    # Found while multi-agent-reviewing this handler: a `startxref`
    # pointer that resolves to neither an `xref` keyword nor a
    # parseable object -- an ordinary corrupt-file shape no fixture
    # here had tried -- raises `NoMethodError: undefined method
    # 'rindex' for nil` from `Document#find_xref_keyword`, inside
    # `Document.open` itself, not `Validator.validate`. An earlier
    # version of this handler left `Document.open` outside the rescue
    # on the strength of "every malformed shape measured opens without
    # raising" -- a contract measured on the shapes tried and wrongly
    # generalised to "every shape" (dev.md's "measured on one input
    # shape and generalised"). Reproduced directly against the real
    # gem, not stubbed: the bytes below are handwritten rather than
    # `PdfBuilder`-built because the corruption is in the trailer's
    # own `startxref` line, which `PdfBuilder` always computes
    # correctly.
    it "is not conformant for a corrupt startxref, rather than raising" do
      bytes = "%PDF-1.4\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" \
              "garbage garbage garbage not an xref and not an object\n" \
              "startxref\n9999\n%%EOF\n".b
      path = PdfBuilder.path_for(bytes)

      report = image_for(path).conformance_report

      expect(report.valid).to eq(:no)
      expect(report.issues).to contain_exactly(
        have_attributes(
          severity: "error", code: "PDF_STRUCTURE_UNREADABLE",
          message: "PDF structure could not be validated", location: nil
        )
      )
    end

    # The rescue wraps `Document.open` and `Validator.validate` --
    # pdfrb's own two calls -- and nothing this handler writes itself.
    # A `NoMethodError` from `Models::Report` construction (a real
    # defect in Claricle's own code, not a validation fault) must
    # still propagate rather than read as nonconformance.
    #
    # Raises on the FIRST call only, then calls through -- not
    # `and_raise` unconditionally. A rescue mistakenly widened to cover
    # `report_for` would swallow the first raise and simply build the
    # `Report` a second time, which this stub's SECOND call lets
    # succeed -- so an unconditional stub could not tell "the rescue
    # correctly excludes report_for" from "it wrongly includes it and
    # retries", since both would observably raise the same error.
    # Measured: this distinction is exactly what an earlier, broader
    # version of this stub missed.
    it "does not rescue a NoMethodError raised outside pdfrb's own calls" do
      calls = 0
      allow(Claricle::Models::Report).to receive(:new).and_wrap_original do |original, **kwargs|
        calls += 1
        raise NoMethodError, "boom" if calls == 1

        original.call(**kwargs)
      end
      path = PdfBuilder.path(name: "valid")

      expect { image_for(path).conformance_report }.to raise_error(NoMethodError, "boom")
    end

    # Found in copilot-review: an earlier version built the mapped
    # `Issue`s (`issue_from`) INSIDE the same method as the rescue, so
    # `Models::Issue.new` raising would have read as an ordinary
    # nonconformant file instead of propagating. Same
    # raise-once-then-succeed stub as the `Models::Report` case above,
    # for the same reason -- and driven against the dangling-reference
    # fixture specifically, since that is the one shape that reaches
    # `issue_from` at all (every raising shape maps through
    # `unreadable_issue` instead, never touching `issue_from`).
    it "does not rescue a NoMethodError raised out of issue construction" do
      calls = 0
      allow(Claricle::Models::Issue).to receive(:new).and_wrap_original do |original, **kwargs|
        calls += 1
        raise NoMethodError, "boom" if calls == 1

        original.call(**kwargs)
      end
      page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 42 0 R >>"
      objects = [[1, 0, PdfBuilder::CATALOG], [2, 0, PdfBuilder::PAGES], [3, 0, page]]
      path = PdfBuilder.path(name: "dangling-issue-construction", objects: objects)

      expect { image_for(path).conformance_report }.to raise_error(NoMethodError, "boom")
    end
  end
end

RSpec.describe "Claricle PDF handler" do
  # Nesting depth is a PLATFORM property, not a constant of PDF. 60,000
  # exhausts the stack on Ruby 3.4 with the default thread stack size,
  # and a larger RUBY_THREAD_VM_STACK_SIZE, another platform or a future
  # Ruby could raise the threshold. Both deep fixtures build their depth
  # from here, and both assert the raise as a PRECONDITION -- so a
  # machine where this no longer suffices fails saying "this fixture
  # stopped raising" rather than passing while testing nothing.
  def nesting = 60_000

  # A method rather than a block-local, so the nested groups' own helper
  # methods can reach it too.
  def pdf_class = Claricle.const_get(:Handlers).const_get(:Pdf)

  let(:handler) { pdf_class.new }

  # Path-born by default. The handler opens the path `with_path` yields,
  # so a path-born image is the shape every read actually takes; the
  # content-born case gets its own examples rather than being the way
  # every other example happens to run.
  def inspect_pdf(path)
    handler.inspection(Claricle::Image.new(format: :pdf, path: path))
  end

  def pdf(**parts) = PdfBuilder.path(**parts)
  def objstm(**parts) = PdfObjstmBuilder.path(**parts)
  def raw_pdf(bytes) = PdfBuilder.write(bytes.b, name: "raw")

  # The baseline's parts, so a fixture overrides exactly one of them.
  def objects(cat: PdfBuilder::CATALOG, pages: PdfBuilder::PAGES, extra: [], gens: [0, 0, 0])
    [[1, gens[0], cat], [2, gens[1], pages], [3, gens[2], PdfBuilder::PAGE]] + extra
  end

  def pages_node(fragment) = "<< /Type /Pages /Kids [3 0 R]#{fragment} >>"

  # A page tree whose `/Count` is the indirect object 4, with that object
  # spelled by the caller. That is a fourth object on top of the
  # baseline's three, so the trailer's `/Size` grows to cover oid 4.
  def indirect_count_pdf(body, **parts)
    pdf(objects: objects(pages: pages_node(" /Count 4 0 R"), extra: [[4, 0, body]]),
        trailer: "<< /Size 5 /Root 1 0 R >>", **parts)
  end

  # What BARE pdfrb does with the same file. Every refusal fixture whose
  # guard is this handler's own asserts this as a precondition, because
  # the guard is worth nothing if the delegate refused the file anyway.
  def bare_walk(path)
    require "eikogram-pdf"
    Eikogram::Pdf::Document.open(path) do |doc|
      catalog = doc.object(doc.trailer[:Root])
      doc.object(catalog.value[:Pages])
    end
  end

  # `SystemStackError` is not a `StandardError`, and fixtures here do
  # raise it -- a deeply nested trailer, a deeply nested object-stream
  # body, and a self-cycling `/Kids` tree -- so it is named alongside
  # `StandardError` rather than reaching for a bare `Exception`.
  def raised_by(path)
    bare_walk(path)
    nil
  rescue StandardError, SystemStackError => e
    e.class
  end

  # Every exception that reached `guarded`, whether or not it swallowed
  # it. `super` runs the real method with a recording block, so the
  # allowlist under test still decides the outcome -- replacing `guarded`
  # outright would have tested the recorder instead.
  def recording_handler
    caught = []
    handler.singleton_class.prepend(recorder_for(caught))
    [handler, caught]
  end

  def recorder_for(caught)
    Module.new do
      define_method(:guarded) do |&block|
        super() do
          block.call
        rescue StandardError, SystemStackError => e
          caught << e.class
          raise
        end
      end
    end
  end

  # Every time this handler's OWN header read runs, one entry per call --
  # not `Eikogram::Pdf::Model::Cos::Stream#decoded_stream`'s call count, which
  # also includes pdfrb's own `ObjectReader#load_from_objstm` read and
  # would make a count here depend on the delegate's internal caching
  # rather than on this handler's.
  def objstm_header_reads
    reads = []
    handler.singleton_class.prepend(Module.new do
      define_method(:uncached_objstm_header_pairs) do |*args|
        reads << args
        super(*args)
      end
    end)
    reads
  end

  # stub_const restores a constant with const_set, which makes it public
  # again -- the same hazard registry_spec's own hook exists for.
  around do |example|
    example.run
  ensure
    pdf_class.send(:private_constant, :DEADLINE_SECONDS)
  end

  def with_deadline(seconds)
    stub_const("#{pdf_class}::DEADLINE_SECONDS", seconds)
  end

  describe "the version, and the gate that reads it" do
    it "reports the baseline exactly, with no dimensions" do
      inspection = inspect_pdf(pdf)

      expect(inspection.format).to eq("pdf")
      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta).to eq("version" => "1.4", "pages" => 1)
      expect([inspection.width, inspection.height, inspection.dpi,
              inspection.color_space]).to all(be_nil)
      expect(inspection.issues).to be_empty
    end

    it "reports the same metadata for a structurally valid CR-only PDF" do
      path = raw_pdf(PdfBuilder.document.gsub("\n", "\r"))

      inspection = inspect_pdf(path)

      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta).to eq("version" => "1.4", "pages" => 1)
      expect(inspection.issues).to be_empty
    end

    it "still refuses a structurally malformed CR-only PDF" do
      path = raw_pdf(PdfBuilder.document(startxref: 999_999).gsub("\n", "\r"))

      inspection = inspect_pdf(path)

      expect(inspection.parse_status).to eq("failed")
      expect(inspection.meta).to be_nil
      expect(inspection.issues.map(&:code)).to eq(["pdf.structure_unreadable"])
    end

    # 1.4 is what the delegate FABRICATES for an unreadable header, so the
    # baseline alone cannot tell a reading from the default.
    it "reads the declared version rather than the delegate's default" do
      expect(inspect_pdf(pdf(first_line: "%PDF-1.7")).meta["version"]).to eq("1.7")
    end

    it "refuses an empty file, though the delegate opens it and offers 1.4" do
      path = raw_pdf("")
      expect(Eikogram::Pdf::Document.open(path, &:version)).to eq("1.4")

      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.meta).to be_nil
    end

    it "refuses garbage, though the delegate opens it too" do
      path = raw_pdf("this is not a pdf at all\n")
      expect(Eikogram::Pdf::Document.open(path, &:version)).to eq("1.4")
      expect(inspect_pdf(path).parse_status).to eq("failed")
    end

    it "refuses a version with no minor digit" do
      expect(inspect_pdf(pdf(first_line: "%PDF-1.")).parse_status).to eq("failed")
    end

    # No document behind them to build, so they stay inline byte strings
    # exactly as detector_spec.rb writes its own PDF cases.
    #
    # The ISSUE CODE, not the status. All three are bodiless, so they
    # report "failed" from the STRUCTURE gate whether or not the header
    # was anchored. Re-measured against the CURRENT gate: deleting `\A`
    # and weakening this example back to `parse_status` alone leaves the
    # whole file green, while `x%PDF-1.4` captures version "1.4". Only
    # the code says which gate refused them.
    it "anchors the declaration at offset zero" do
      ["x%PDF-1.4", "%PDF", " %PDF-1.4"].each do |bytes|
        inspection = inspect_pdf(raw_pdf(bytes))
        expect(inspection.parse_status).to eq("failed"), bytes
        expect(inspection.issues.first.code).to eq("pdf.header_unreadable"), bytes
      end
    end

    # The two prefix traps, and the precondition is the point: a regex
    # without the lookahead captures "1.7" for BOTH of them.
    it "refuses a numeric prefix that is not the whole declaration" do
      { "%PDF-1.7junk" => "junk_version", "%PDF-1.7.2" => "dotted_version" }.each_key do |line|
        expect(line[/\A%PDF-(\d+\.\d+)/, 1]).to eq("1.7")
        expect(inspect_pdf(pdf(first_line: line)).parse_status).to eq("failed")
      end
    end

    # Without this the group proves nothing: a body that was also missing
    # a Catalog would report "failed" whatever the gate did, and the
    # refusals above would be right for the wrong reason.
    it "refuses those bodies ONLY because of their header" do
      ["%PDF-x.y", "%PDF-1.7junk", "%PDF-1.7.2", PdfBuilder.padded_version_line(4096)]
        .each do |line|
          expect(inspect_pdf(pdf(first_line: line)).parse_status).to eq("failed"), line[0, 20]
        end

      inspection = inspect_pdf(pdf)
      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta["pages"]).to eq(1)
    end

    # The detector's PDF signature is a bare `%PDF-`, so a file this gate
    # must refuse is routed here in the first place. That gap is what the
    # gate closes, and this asserts the gap is real.
    it "is reached through the detector's bare %PDF- signature" do
      path = pdf(first_line: "%PDF-x.y")
      expect(Claricle.detect(File.binread(path))).to eq(:pdf)
      expect(Claricle::Image.from_path(path).inspection.parse_status).to eq("failed")
    end

    # A MEASURED CONCESSION, not a loosened guard. `duck-small.pdf` on
    # this machine -- ImageMagick 4.2.8, 2001 -- writes `%PDF-1.1` then a
    # SPACE then LF. pdfrb reads it, poppler reads it and calls it 1.1,
    # and this handler used to report `pdf.header_unreadable`: a false
    # refusal of a readable document, found by running the gate over the
    # real PDFs on the filesystem.
    it "accepts trailing horizontal whitespace after the declaration" do
      { "a space" => "%PDF-1.1 ", "a tab" => "%PDF-1.1\t",
        "several" => "%PDF-1.1 \t " }.each do |label, line|
        inspection = inspect_pdf(pdf(first_line: line))

        expect(inspection.parse_status).to eq("ok"), label
        expect(inspection.meta["version"]).to eq("1.1"), label
      end
    end

    it "accepts trailing whitespace that runs to EOF with no terminator" do
      inspection = inspect_pdf(raw_pdf("%PDF-1.1  "))

      expect(inspection.parse_status).to eq("failed")
      expect(inspection.issues.first.code).to eq("pdf.structure_unreadable")
    end

    # The SAME guard proven in the other direction, and it is what stops
    # a later reader collapsing the lookahead to the one-character class
    # `[ \t\r\n]`. Measured, that shorter form accepts BOTH of these and
    # reports "1.4", because it only has to match the single byte after
    # the digits. Requiring the LINE to end is the whole difference.
    it "still refuses junk behind that whitespace" do
      { "space then junk" => "%PDF-1.4 junk", "tab then junk" => "%PDF-1.4\tjunk" }
        .each do |label, line|
          inspection = inspect_pdf(pdf(first_line: line))

          expect(inspection.parse_status).to eq("failed"), label
          expect(inspection.issues.first.code).to eq("pdf.header_unreadable"), label
        end
    end

    it "keeps both version components unbounded" do
      expect(inspect_pdf(pdf(first_line: "%PDF-12.345")).meta["version"]).to eq("12.345")
    end

    it "accepts CR and CRLF header terminators" do
      expect(inspect_pdf(pdf(eol: "\r")).meta["version"]).to eq("1.4")
      expect(inspect_pdf(pdf(eol: "\r\n")).meta["version"]).to eq("1.4")
    end

    # The capture is matched against a BINARY view. An ASCII-only
    # document would pass this against a handler that never re-tagged at
    # all, so the fixture carries 0xFF 0xFE 0x80 right behind the header.
    it "re-tags the captured version as valid UTF-8, over high bytes" do
      path = pdf(first_line: "%PDF-1.7", eol: "\n%\xFF\xFE\x80\n".b)
      expect(File.binread(path)).to include("\xFF\xFE\x80".b)

      version = inspect_pdf(path).meta["version"]
      expect(version).to eq("1.7")
      expect(version.encoding).to eq(Encoding::UTF_8)
      expect(version).to be_valid_encoding
    end

    it "discards a captured version when a later stage fails" do
      path = pdf(startxref: 999_999)
      expect(File.binread(path)).to start_with("%PDF-1.4")

      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.meta).to be_nil
    end
  end

  describe "the version the Catalog claims" do
    # A Catalog carrying `/Version`, with the header spelled by the
    # caller. Object 4 exists so a Reference has something to point at.
    def versioned(header, fragment, target: "/1.7")
      pdf(first_line: header,
          objects: objects(cat: "<< /Type /Catalog /Pages 2 0 R #{fragment} >>",
                           extra: [[4, 0, target]]),
          trailer: "<< /Size 5 /Root 1 0 R >>")
    end

    def version_of(header, fragment, **rest)
      inspect_pdf(versioned(header, fragment, **rest)).meta["version"]
    end

    it "takes the Catalog's version when it is the later one" do
      expect(version_of("%PDF-1.4", "/Version /1.7")).to eq("1.7")
    end

    it "publishes only Catalog versions within the metadata size limit" do
      at_limit = "1.#{"9" * 1022}"
      over_limit = "#{at_limit}9"

      published = [at_limit, over_limit].map do |token|
        version_of("%PDF-1.4", "/Version /#{token}")
      end
      expect(published).to eq([at_limit, "1.4"])
    end

    # MANDATORY. No real PDF measured here runs in this direction, so a
    # corpus-driven spec passes against a "prefer the Catalog" rule;
    # only a synthetic file in the earlier direction fails it. A real
    # file like this has true version 1.7, and poppler agrees.
    #
    # Not the ONLY example that catches that rule -- measured, mutating
    # `highest_version` to return the Catalog's turns this AND the
    # numeric-comparison example below red, because its 1.10-vs-1.9 row
    # runs in this direction too. This one is the direct statement of
    # the property; that one catches it as a side effect.
    it "keeps the header's version when the Catalog claims an EARLIER one" do
      expect(version_of("%PDF-1.7", "/Version /1.3")).to eq("1.7")
    end

    # Integer pairs, not strings and not floats. Measured: `"1.10" >
    # "1.9"` is FALSE, and `1.10 == 1.1` collides. Driven in BOTH
    # directions so neither operand can be the one that happens to win.
    it "compares the two numerically, not as strings" do
      expect(version_of("%PDF-1.9", "/Version /1.10")).to eq("1.10")
      expect(version_of("%PDF-1.10", "/Version /1.9")).to eq("1.10")
    end

    # `/Version` arrives as a Symbol for a Name, but as a String, Float,
    # Array or Reference for anything else -- all measured. Only a Symbol
    # that is a well-formed version is believed, so this reading is
    # exactly as strict as the header gate, which refuses `%PDF-1.7.2`.
    it "believes only a well-formed Name, and falls back to the header" do
      { "/Version /1.7.2" => "a three-part Name",
        "/Version /X" => "a non-numeric Name",
        "/Version /" => "an empty Name",
        "/Version (1.7)" => "a String",
        "/Version 1.7" => "a Float",
        "/Version [1 7]" => "an Array",
        "" => "no /Version at all" }.each do |fragment, label|
        expect(version_of("%PDF-1.4", fragment)).to eq("1.4"), label
      end
    end

    it "follows an indirect /Version through the checked resolver" do
      expect(version_of("%PDF-1.4", "/Version 4 0 R")).to eq("1.7")
    end

    # Through `Resolver.resolve`, never `document.object` -- otherwise
    # this one key bypasses the generation guard every other reference
    # here goes through. Bare pdfrb resolves it anyway, which is the
    # whole reason the guard exists.
    it "refuses an indirect /Version whose generation does not match" do
      path = versioned("%PDF-1.4", "/Version 4 9 R")
      Eikogram::Pdf::Document.open(path) do |doc|
        expect(doc.xref[4].gen).to eq(0)
        expect(doc.object(Eikogram::Pdf::Model::Reference.new(4, 9)).value).to eq(:"1.7")
      end

      expect(inspect_pdf(path).meta["version"]).to eq("1.4")
    end

    # The structure gate hands back the Catalog now. The node stays the
    # flag: a Catalog that resolves while its /Pages does not must still
    # report "failed", not a truthy pair whose second half is nil.
    it "still fails the structure gate when only the Catalog resolves" do
      path = pdf(objects: objects(cat: "<< /Type /Catalog /Version /1.7 >>"))

      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.issues.first.code).to eq("pdf.structure_unreadable")
    end

    # Guarded on its own, so a Catalog whose /Version cannot be read
    # costs the version raise and nothing else.
    it "still reports the header version and the count when /Version raises" do
      path = versioned("%PDF-1.4", "/Version 4 0 R", target: "<< /V 1")

      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta).to eq("version" => "1.4", "pages" => 1)
    end
  end

  describe "how far the header read goes" do
    # 1024 is read, 1025 is refused, and each is driven twice -- once
    # ending at EOF and once with further input -- because `\z` and a line
    # terminator are different exits from the same regex.
    it "reads a first line of exactly HEADER_SCAN_BYTES" do
      { "" => "eof", "% more\n" => "more" }.each do |suffix, label|
        line = PdfBuilder.padded_version_line(1024)
        expect(line.bytesize).to eq(1024)

        inspection = inspect_pdf(pdf(first_line: line, suffix: suffix))
        expect(inspection.parse_status).to eq("ok"), label.to_s
        expect(inspection.meta["version"].bytesize).to eq(1019)
        expect(inspection.meta["pages"]).to eq(1)
      end
    end

    it "refuses a first line one byte longer" do
      { "" => "eof", "% more\n" => "more" }.each do |suffix, label|
        line = PdfBuilder.padded_version_line(1025)
        expect(line.bytesize).to eq(1025)
        expect(inspect_pdf(pdf(first_line: line, suffix: suffix)).parse_status)
          .to eq("failed"), label.to_s
      end
    end

    # The other disjunct of the read bound. A short read is a real end of
    # file, so `\z` means what it says and the version is read; only the
    # missing document then refuses it.
    #
    # This example was added because every `PdfBuilder` document carries
    # an `eol`, so at the time nothing had an UNTERMINATED first line and
    # dropping `prefix.bytesize <= HEADER_SCAN_BYTES ||` left the suite
    # green. That is NO LONGER the only cover: the trailing-whitespace
    # fix added "accepts trailing whitespace that runs to EOF", which
    # also has no terminator and also turns red. Re-measured -- removing
    # both this example and the disjunct is what goes green now.
    it "accepts a first line that ends at EOF with no terminator" do
      inspection = inspect_pdf(raw_pdf("%PDF-1.4"))

      expect(inspection.parse_status).to eq("failed")
      expect(inspection.issues.first.code).to eq("pdf.structure_unreadable")
    end

    # The `<=` in `terminated?` is a boundary, and exactly ONE input in
    # the world discriminates it: a first line of exactly
    # HEADER_SCAN_BYTES bytes ending at PHYSICAL EOF with no terminator.
    # Measured, mutating `<=` to `<`:
    #
    #   1023 at EOF   structure_unreadable  both ways
    #   1024 at EOF   structure_unreadable -> header_unreadable  <- moves
    #   1025 at EOF   header_unreadable     both ways
    #
    # The terminated rows above cannot cover it. `PdfBuilder.document`
    # always appends `eol`, so every one of them carries a terminator
    # inside the read and leaves by the terminator exit; only a raw file
    # that IS its own first line leaves by `\z`. Both shapes are kept --
    # these are the only cover for the `\z` exit, those for the other.
    #
    # The ISSUE CODE, not the status. All three rows report "failed",
    # because a file that is nothing but a header line has no document
    # behind it. Only the code says whether the GATE accepted the line
    # and the structure then refused the document, or the gate refused
    # the line outright.
    it "accepts a first line of exactly HEADER_SCAN_BYTES ending at EOF" do
      line = PdfBuilder.padded_version_line(1024)
      expect(line.bytesize).to eq(1024)

      inspection = inspect_pdf(raw_pdf(line))
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.issues.first.code).to eq("pdf.structure_unreadable")
    end

    it "refuses a first line one byte longer ending at EOF" do
      inspection = inspect_pdf(raw_pdf(PdfBuilder.padded_version_line(1025)))

      expect(inspection.issues.first.code).to eq("pdf.header_unreadable")
    end

    it "refuses a first line far past the bound" do
      expect(inspect_pdf(pdf(first_line: PdfBuilder.padded_version_line(4096))).parse_status)
        .to eq("failed")
    end

    # A short read would let `\z` pass on a line the gate only saw part
    # of, which is not a refusal but a plausible WRONG version.
    it "takes at most HEADER_SCAN_BYTES + 1 bytes from the yielded path" do
      path = pdf(suffix: "%#{"p" * 20_000}\n")
      lengths = []
      allow(File).to receive(:open).and_call_original
      allow(File).to receive(:open).with(path, "rb").and_wrap_original do |original, *args, &block|
        original.call(*args) do |file|
          spy = Object.new
          spy.define_singleton_method(:read) do |count|
            lengths << count
            file.read(count)
          end
          block.call(spy)
        end
      end

      inspect_pdf(path)
      expect(lengths).to eq([1025])
    end

    it "never reaches for the image's bytes on a path-born image" do
      image = Claricle::Image.new(format: :pdf, path: pdf)
      allow(image).to receive(:content).and_raise("the handler read image.content")

      expect(handler.inspection(image).meta["pages"]).to eq(1)
    end

    # The non-block branch of Document.open is a `File.binread` into a
    # StringIO held for the document's life. Measured on 1 MB: its
    # `doc.io.string` is exactly the file.
    # What the HANDLER passed, not what this wrapper did. Recording only
    # `doc.io` proves nothing: the wrapper below calls the block form
    # itself, so `seen` is a File however the handler asked -- measured,
    # rewriting `open_document` to the non-block form left this green.
    it "takes the block form, so no whole-file buffer is retained" do
      seen = nil
      gave_block = nil
      allow(Eikogram::Pdf::Document).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
        gave_block = !block.nil?
        original.call(*args, **kwargs) { |doc| seen = doc.io and block.call(doc) }
      end

      expect(inspect_pdf(pdf).parse_status).to eq("ok")
      expect(gave_block).to be(true)
      expect(seen).to be_a(File)
      expect(seen).not_to respond_to(:string)
    end
  end

  describe "reading a key raw, and the mutation that makes it necessary" do
    # Every row, not just the spoiling one: pinning only the last
    # would let a later draft re-forbid the safe reads and make this
    # design impossible again. Each row opens its OWN document, because
    # the typed subscript mutates permanently.
    it "keeps /Count raw unless the SAME key was read typed first" do
      readers = { nothing: nil, raw_other: ->(n) { n.value[:Type] },
                  typed_other: ->(n) { n[:Type] }, typed_same: ->(n) { n[:Count] } }
      results = readers.transform_values do |first|
        Eikogram::Pdf::Document.open(pdf(objects: objects(pages: pages_node(" /Count 5.0")))) do |doc|
          node = bare_pages(doc)
          first&.call(node)
          node.value[:Count]
        end
      end

      expect(results).to eq(nothing: 5.0, raw_other: 5.0, typed_other: 5.0, typed_same: 5)
    end

    # Worse than losing a Float: the typed read on /Pages destroys the
    # REFERENCE, and the generation guard then has nothing left to check.
    it "keeps /Pages a Reference unless the SAME key was read typed first" do
      readers = { nothing: nil, typed_other: ->(c, _d) { c[:Type] },
                  typed_same: ->(c, _d) { c[:Pages] },
                  page_count: ->(_c, d) { d.catalog.page_count } }
      results = readers.transform_values do |first|
        Eikogram::Pdf::Document.open(pdf) do |doc|
          catalog = doc.object(doc.trailer[:Root])
          first&.call(catalog, doc)
          catalog.value[:Pages].class
        end
      end

      expect(results).to eq(nothing: Eikogram::Pdf::Model::Reference,
                            typed_other: Eikogram::Pdf::Model::Reference,
                            typed_same: Eikogram::Pdf::Model::Type::PageTreeNode,
                            page_count: Eikogram::Pdf::Model::Type::PageTreeNode)
    end

    # So a refactor reaching for `document.catalog` turns this red rather
    # than silently retiring the generation guard.
    it "leaves /Pages a Reference after a whole inspection" do
      seen = nil
      allow(Eikogram::Pdf::Document).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
        original.call(*args, **kwargs) do |doc|
          block.call(doc)
          seen = doc.object(doc.trailer[:Root]).value[:Pages].class
        end
      end

      expect(inspect_pdf(pdf).parse_status).to eq("ok")
      expect(seen).to be(Eikogram::Pdf::Model::Reference)
    end

    it "reports no count for a Float, however the file spells it" do
      inspection = inspect_pdf(pdf(objects: objects(pages: pages_node(" /Count 5.0"))))
      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta).to eq("version" => "1.4")
    end
  end

  describe "the structure gate" do
    it "refuses a header-only file the delegate opens happily" do
      path = raw_pdf("%PDF-1.4\n")
      expect(Eikogram::Pdf::Document.open(path, &:trailer)).to be_nil

      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.meta).to be_nil
    end

    # It passes the version gate AND opens; only the trailer check stops
    # it. The nil trailer is a gate check rather than a rescued
    # NoMethodError, so a pdfrb release that fixes its own error handling
    # cannot retire the refusal.
    it "refuses a file truncated mid-body, on the trailer and not a rescue" do
      path = raw_pdf(PdfBuilder.document[0, 60])
      expect(Eikogram::Pdf::Document.open(path, &:trailer)).to be_nil

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    it "refuses a real trailer that carries no /Root" do
      path = pdf(trailer: "<< /Size 4 >>")
      trailer = Eikogram::Pdf::Document.open(path, &:trailer)
      expect(trailer).to be_instance_of(Hash)
      expect(trailer).not_to have_key(:Root)

      expect(inspect_pdf(path).parse_status).to eq("failed")
    end

    # All three refused DETERMINISTICALLY. Without the Reference guard a
    # nil or an Integer reaches `.value` and the NoMethodError after it
    # made the outcome right by accident.
    it "refuses an absent, dangling or scalar /Pages with nothing rescued" do
      { absent: "<< /Type /Catalog >>",
        dangling: "<< /Type /Catalog /Pages 9 0 R >>",
        scalar: "<< /Type /Catalog /Pages 7 >>" }.each do |label, catalog|
        caught = recording_handler.last
        expect(inspect_pdf(pdf(objects: objects(cat: catalog))).parse_status)
          .to eq("failed"), label.to_s
        expect(caught).to be_empty, label.to_s
      end
    end

    it "refuses the right shape carrying the wrong /Type, with nothing rescued" do
      { root: objects(cat: "<< /Type /NotCatalog /Pages 2 0 R >>"),
        pages: objects(pages: "<< /Type /NotPages /Kids [3 0 R] /Count 1 >>") }
        .each do |label, parts|
          caught = recording_handler.last
          expect(inspect_pdf(pdf(objects: parts)).parse_status).to eq("failed"), label.to_s
          expect(caught).to be_empty, label.to_s
        end
    end

    it "refuses an unterminated dictionary and an unterminated string" do
      { "<< /Type /Catalog /Pages 2 0 R" => Eikogram::Pdf::SyntaxError,
        "<< /Type /Catalog /T (abc >>" => Eikogram::Pdf::LexError }.each do |catalog, klass|
        path = pdf(objects: objects(cat: catalog))
        expect(raised_by(path)).to be(klass)

        caught = recording_handler.last
        expect(inspect_pdf(path).parse_status).to eq("failed")
        expect(caught).to include(klass)
      end
    end
  end

  describe "the generation guard" do
    # Equality, in all four shapes. A handler testing `reference.gen == 0`
    # passes two of the refusals and still rejects a valid generation-9
    # document, so both accepting rows are named too.
    it "accepts a reference whose generation matches its xref entry" do
      expect(inspect_pdf(pdf).meta["pages"]).to eq(1)

      nine = pdf(objects: objects(gens: [9, 0, 0]), trailer: "<< /Size 4 /Root 1 9 R >>")
      expect(File.binread(nine)).to include("1 9 obj")
      expect(inspect_pdf(nine).meta["pages"]).to eq(1)
    end

    # Each carries the precondition that bare pdfrb resolves it ANYWAY:
    # pdfrb matches on object number alone, so this guard is the whole of
    # the guarantee and nothing else would catch its loss.
    it "refuses every mismatch, though bare pdfrb resolves all of them" do
      { entry_zero_reference_nine: pdf(trailer: "<< /Size 4 /Root 1 9 R >>"),
        pages_zero_reference_nine: pdf(objects: objects(cat: "<< /Type /Catalog /Pages 2 9 R >>")),
        entry_nine_reference_zero: pdf(objects: objects(gens: [9, 0, 0])) }.each do |label, path|
        expect(raised_by(path)).to be_nil, label.to_s
        expect(bare_walk(path).value[:Type]).to eq(:Pages), label.to_s

        caught = recording_handler.last
        expect(inspect_pdf(path).parse_status).to eq("failed"), label.to_s
        expect(caught).to be_empty, label.to_s
      end
    end
  end

  describe "compressed objects" do
    it "inspects a document whose catalog and page tree are compressed" do
      path = objstm
      Eikogram::Pdf::Document.open(path) do |doc|
        expect(doc.xref[1].type).to be(:compressed)
        expect(doc.xref[1].gen).to be_nil
        expect(doc.object(doc.trailer[:Root]).value[:Pages])
          .to be_a(Eikogram::Pdf::Model::Reference)
      end

      expect(inspect_pdf(path).meta).to eq("version" => "1.5", "pages" => 1)
    end

    # pdfrb performs NO generation check on the compressed path --
    # `add_compressed` never records one -- so this guard is ONE of two
    # guarantees on this path; the other is the oid check below, for what
    # pdfrb's own generation check by definition cannot catch: the file's
    # own object-stream header naming a different object at the index the
    # xref points at.
    it "refuses a compressed reference asking for a non-zero generation" do
      path = objstm(root: "1 1 R")
      expect(bare_walk(path).value[:Type]).to eq(:Pages)

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # ISO 32000-1 7.5.7: the xref-declared object number and the object
    # stream's OWN stored number at that index must agree. pdfrb's
    # `ObjectReader#load_from_objstm` (measured against pdfrb-0.7.49
    # lib/pdfrb/source/object_reader.rb:119-129) discards the stored number
    # and relabels whatever it finds at the index with the oid the xref
    # asked for -- so it cannot detect this itself, and the generation
    # guard above does not help: `add_compressed` never records one.
    #
    # Two Pages bodies, one honest (`/Count 1`) and one not (`/Count
    # 999`), placed so that pointing oid 2's compressed entry at index 1
    # is the legitimate case -- already covered by "inspects a document
    # whose catalog and page tree are compressed" above, which is why
    # that variant is not repeated here -- and pointing it at index 2
    # instead is this defect: the ObjStm's own header at index 2 declares
    # oid 3, not 2, which is exactly the disagreement 7.5.7 forbids.
    # Precondition: bare pdfrb resolves this anyway and hands back the
    # WRONG object's value, which is the defect this guard exists for.
    it "refuses a compressed reference whose index disagrees with the ObjStm's own header" do
      pages_honest = "<< /Type /Pages /Kids [] /Count 1 >>"
      pages_other = "<< /Type /Pages /Kids [] /Count 999 >>"
      path = objstm(bodies: [PdfBuilder::CATALOG, pages_honest, pages_other],
                    entries: { 2 => [2, PdfObjstmBuilder::OBJSTM_OID, 2] })

      Eikogram::Pdf::Document.open(path) do |doc|
        expect(doc.xref[2].type).to be(:compressed)
        expect(doc.xref[2].index).to eq(2)
        mislabeled = doc.object(Eikogram::Pdf::Model::Reference.new(2, 0))
        expect(mislabeled.value[:Count]).to eq(999)
      end

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # An object stream is never itself stored inside another object
    # stream (7.5.7): resolving one requires the containing stream's own
    # xref entry to be `:in_use`. Without checking that FIRST, a crafted
    # xref naming a `:compressed` container would send the new check's own
    # `document.object` call straight into pdfrb's compressed-resolution
    # path a second time, with none of this file's guards applied to that
    # inner hop.
    it "refuses a compressed entry whose object stream is itself marked compressed" do
      path = objstm(entries: { PdfObjstmBuilder::OBJSTM_OID => [2, PdfObjstmBuilder::OBJSTM_OID, 0] })

      Eikogram::Pdf::Document.open(path) do |doc|
        expect(doc.xref[PdfObjstmBuilder::OBJSTM_OID].type).to be(:compressed)
      end

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # One eager `map` over every declared pair, memoised on the first
    # compressed object anyone resolves. In this handler that is the
    # CATALOG, so a poisoned value anywhere in the stream body fails the
    # structure gate whatever index it sits at.
    it "fails the structure gate on a poisoned stream body, before any count read" do
      { Eikogram::Pdf::LexError => "(abc\\",
        Eikogram::Pdf::ParseError::NestingDepthExceeded => nested_array }
        .each do |klass, body|
          path = objstm(bodies: [PdfBuilder::CATALOG, PdfBuilder::PAGES, body])
          expect(raised_by(path)).to be(klass)

          caught = recording_handler.last
          allow(handler).to receive(:count_read).and_call_original
          expect(inspect_pdf(path).parse_status).to eq("failed")
          expect(caught).to include(klass)
          expect(handler).not_to have_received(:count_read)
        end
    end

    # Measured individually against the fix (each case run alone, not
    # inferred): `compressed_oid_matches?` reads `objstm.decoded_stream`
    # and `/First` for every one of these malformed streams too, so
    # `Eikogram::Pdf::MalformedPdfError` (the ObjStm object absent entirely),
    # `Eikogram::Pdf::ParseError` (missing /N -- only raised once resolution
    # reaches pdfrb's own `ObjectStreamReader.read`, since the new check
    # never looks at /N) and `ArgumentError` (an invalid Predictor,
    # raised decoding the very bytes the new check also needs) are all
    # UNCHANGED: still raised, still caught here. `TypeError` moved out
    # below -- it is the one case the new check now intercepts itself.
    it "reports failed for every other malformed object stream, naming its class" do
      { Eikogram::Pdf::MalformedPdfError => { omit_stream: true },
        Eikogram::Pdf::ParseError => { stream_dict: objstm_dict("/First 12") },
        Eikogram::Pdf::FilterError => { stream_dict: objstm_dict(
          "/N 3 /First 12 /DecodeParms << /Predictor 12 /Columns -1 >>"
        ) } }.each do |klass, parts|
        path = objstm(**parts)
        expect(raised_by(path)).to be(klass)

        caught = recording_handler.last
        expect(inspect_pdf(path).parse_status).to eq("failed")
        expect(caught).to include(klass)
      end
    end

    # `/First` is checked by `compressed_oid_matches?` itself (it slices
    # the header on it before any byte reaches pdfrb's own reader), so a
    # non-Integer `/First` is now refused by that type check directly --
    # bare pdfrb still raises `TypeError` reaching in without it.
    it "refuses a compressed entry whose object stream declares a non-integer /First" do
      path = objstm(stream_dict: objstm_dict("/N 3 /First /Bad"))
      expect(raised_by(path)).to be(TypeError)

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # Precondition: this is the SAME malformed file the old test named
    # under `NoMethodError` -- oid 4 (the ObjStm) marked `:free` instead of
    # `:in_use` -- and bare pdfrb still raises `NoMethodError` reaching
    # into it directly. `compressed_oid_matches?`'s container check now
    # refuses it cleanly, so the handler no longer needs pdfrb to raise
    # to reach "failed". This example does not by itself prove
    # `document.object` is skipped for a free container (a free entry
    # also resolves to `nil` through the delegate, which the next check
    # would refuse too) -- that specific "before the delegate is ever
    # asked" guarantee is what the sibling "itself marked compressed"
    # example above proves, via the `SystemStackError` it stops.
    it "refuses a compressed entry whose object stream itself is marked free" do
      path = objstm(entries: { 4 => [0, 0, 65_535] })
      expect(raised_by(path)).to be(NoMethodError)

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # `/First` past the end of the decoded stream is the one bound
    # `objstm_header_tokens` checks that is NOT already exercised by a
    # dedicated spec: dropping it does not raise anywhere near the check
    # itself, it makes `byteslice` return a short (not nil, not out of
    # range) String that `split` happily tokenizes -- a silent wrong
    # answer shape, not a clean crash the way a negative or non-Integer
    # `/First` is. Bare pdfrb still catches this particular fixture on
    # its own (a `/First` this far past the payload also breaks pdfrb's
    # own header/value split), which is why `caught` alone could not
    # distinguish "our guard fired" from "pdfrb raised and was caught" --
    # confirmed by hand that `caught` is empty, i.e. our bound refuses it
    # BEFORE the delegate ever raises.
    it "refuses a compressed entry whose object stream declares a /First past the end of its own decoded bytes" do
      path = objstm(stream_dict: objstm_dict("/N 3 /First 999999"))
      expect(raised_by(path)).to be(Eikogram::Pdf::ParseError)

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # Regression: `compressed_oid_matches?` re-reads the ObjStm's header
    # for every compressed object it checks, unless the read is cached
    # per `obj_stm_oid`. Measured on the default fixture below (Catalog
    # and Pages both compressed into ONE object stream, so
    # `structure_gate` resolves two distinct compressed oids from it):
    # without the cache this read ran twice, once per resolve, on top of
    # pdfrb's own separate decode of the same bytes -- a cost that grows
    # with every compressed object touched rather than with the number of
    # object streams in the file.
    it "reads a shared object stream's header once, however many of its objects are resolved" do
      path = objstm
      reads = objstm_header_reads
      expect(inspect_pdf(path).meta).to eq("version" => "1.5", "pages" => 1)
      expect(reads.length).to eq(1)
    end
  end

  def objstm_dict(fields)
    "<< /Type /ObjStm #{fields} /Length LENGTH /Filter /FlateDecode >>"
  end

  describe "the count read" do
    # The whole set, each asserting the value or class the DELEGATE
    # produced, so the example says why the count was dropped rather than
    # only that it was.
    it "reports ok with no count for every unreadable /Count" do
      { missing: [pages_node(""), nil],
        nonnumeric: [pages_node(" /Count /Bad"), :Bad],
        negative: [pages_node(" /Count -3"), -3],
        float: [pages_node(" /Count 5.0"), 5.0] }.each do |label, (node, raw)|
        path = pdf(objects: objects(pages: node))
        count = Eikogram::Pdf::Document.open(path) { |doc| bare_pages(doc).value[:Count] }
        expect(count).to eq(raw), label.to_s

        expect(inspect_pdf(path).meta).to eq("version" => "1.4"), label.to_s
      end
    end

    it "reports ok with no count for an indirect /Count that is not a whole number" do
      { float: ["5.0", 5.0], name: ["/Bad", :Bad] }.each do |label, (body, resolved)|
        path = indirect_count_pdf(body)
        expect(Eikogram::Pdf::Document.open(path) { |doc| bare_pages(doc).value[:Count] })
          .to be_a(Eikogram::Pdf::Model::Reference)
        expect(bare_count(path)).to eq(resolved), label.to_s

        expect(inspect_pdf(path).meta).to eq("version" => "1.4"), label.to_s
      end
    end

    it "reports ok with no count when resolving /Count raises" do
      { "<< /V 1" => Eikogram::Pdf::SyntaxError, "(abc" => Eikogram::Pdf::LexError }.each do |body, klass|
        path = indirect_count_pdf(body)
        caught = recording_handler.last

        inspection = inspect_pdf(path)
        expect(inspection.parse_status).to eq("ok")
        expect(inspection.meta).to eq("version" => "1.4")
        expect(caught).to eq([klass])
      end
    end

    # Bare pdfrb resolves it anyway, by object number alone.
    it "refuses an indirect /Count whose generation does not match" do
      path = pdf(objects: objects(pages: pages_node(" /Count 4 9 R"), extra: [[4, 0, "1"]]),
                 trailer: "<< /Size 5 /Root 1 0 R >>")
      expect(bare_count(path)).to eq(1)

      caught = recording_handler.last
      expect(inspect_pdf(path).meta).to eq("version" => "1.4")
      expect(caught).to be_empty
    end

    # Outcome cannot discriminate this guard: pdfrb's own `object` also
    # answers nil for a free entry, so a handler with no entry-type check
    # reports exactly the same thing. The MECHANISM can. The guard exists
    # so a reference the xref does not authorise is never handed to the
    # delegate at all, and that is what this asserts.
    it "never asks the delegate to resolve a /Count whose entry is free" do
      path = pdf(objects: objects(pages: pages_node(" /Count 4 0 R"), extra: [[4, 0, "1"]]),
                 entries: { 4 => { type: "f" } }, trailer: "<< /Size 5 /Root 1 0 R >>")
      Eikogram::Pdf::Document.open(path) do |doc|
        expect(doc.xref[4].type).to be(:free)
        expect(doc.object(Eikogram::Pdf::Model::Reference.new(4, 0))).to be_nil
      end

      asked = asked_of_delegate
      expect(inspect_pdf(path).meta).to eq("version" => "1.4")
      expect(asked.map(&:oid)).to eq([1, 2])
    end

    # Precondition only: what BARE pdfrb does with these two shapes of a
    # bad index -- an out-of-range one returns nil, a huge one raises.
    # `compressed_oid_matches?`'s own bounds check (`slot < pairs.length`)
    # now refuses BOTH before `document.object` is ever called, so neither
    # reaches pdfrb through the handler and neither is caught by
    # `guarded` -- there is nothing for it to catch.
    it "handles both shapes of a bad object-stream index" do
      { out_of_range: [[1, 4, 2], 9, nil],
        huge: [[1, 4, 8], (2**64) - 1, RangeError] }.each do |label, (widths, index, klass)|
        path = objstm(bodies: [PdfBuilder::CATALOG, pages_node(" /Count 6 0 R"),
                               PdfBuilder::PAGE],
                      widths: widths, entries: { 6 => [2, 4, index] })
        expect(bare_count_raise(path)).to be(klass), label.to_s

        caught = recording_handler.last
        expect(inspect_pdf(path).meta).to eq("version" => "1.5"), label.to_s
        expect(caught).to be_empty, label.to_s
      end
    end

    # `pages.count` walks /Kids and recurses forever here -- but ONLY
    # when /Count is missing, which is why this fixture omits it. The
    # handler never messages `pages` at all, and that is the assertion:
    # the outcome alone would be identical if it did and were rescued.
    it "never messages Document#pages, even on a self-cycling /Kids tree" do
      path = pdf(objects: objects(pages: "<< /Type /Pages /Kids [2 0 R] >>"))
      expect(File.binread(path)).not_to include("/Count")
      expect { Eikogram::Pdf::Document.open(path) { |doc| doc.pages.count } }
        .to raise_error(Eikogram::Pdf::ValidationError, /cyclic page tree/)

      expect_any_instance_of(Eikogram::Pdf::Document).not_to receive(:pages)
      expect(inspect_pdf(path).meta).to eq("version" => "1.4")
    end
  end

  describe "counts that ARE read" do
    it "reports the DECLARED figure, whatever the page tree really holds" do
      path = pdf(objects: objects(pages: pages_node(" /Count 999")))
      expect(File.binread(path).scan("/Type /Page ").size).to eq(1)

      expect(inspect_pdf(path).meta["pages"]).to eq(999)
    end

    it "reports a count reached through a checked reference" do
      expect(inspect_pdf(indirect_count_pdf("1")).meta["pages"]).to eq(1)
    end

    # Zero is truthy in Ruby, so this is the row that stops a `if raw`
    # guard dropping a legitimate declaration.
    it "reports a declared zero rather than omitting the key" do
      path = pdf(objects: objects(pages: "<< /Type /Pages /Kids [] /Count 0 >>"))
      expect(inspect_pdf(path).meta).to eq("version" => "1.4", "pages" => 0)
    end

    it "publishes only counts within the metadata size limit" do
      at_limit = "9" * 1024
      over_limit = "1#{"0" * 1024}"
      published = [at_limit, over_limit].map do |digits|
        path = objstm(bodies: [PdfBuilder::CATALOG, pages_node(" /Count #{digits}"),
                               PdfBuilder::PAGE])
        inspect_pdf(path).meta["pages"]&.to_s
      end

      expect(published).to eq([at_limit, nil])
    end
  end

  describe "failures at open" do
    it "reports failed for each way the delegate refuses to open a file" do
      open_failures.each do |label, (path, klass)|
        expect(open_raised_by(path)).to be(klass), label.to_s
        expect(inspect_pdf(path).parse_status).to eq("failed"), label.to_s
      end
    end

    # A far startxref used to make `Document.open` raise `NoMethodError`
    # from `find_xref_keyword`; eikogram-pdf 0.8.13 recovers and hands
    # back a document with no trailer instead. The handler must still
    # refuse the file.
    it "reports failed for a far startxref the delegate opens without a trailer" do
      path = pdf(startxref: 999_999)

      expect(open_raised_by(path)).to be_nil
      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.issues.map(&:code)).to eq(["pdf.structure_unreadable"])
    end

    # The delegate now bounds its parser nesting depth instead of
    # exhausting the Ruby stack; the handler still reports the file failed.
    it "reports failed on a trailer nested past the parser's depth limit" do
      path = deep_trailer_pdf
      expect(open_raised_by(path)).to be_nil
      expect(inspect_pdf(path).parse_status).to eq("failed")
    end
  end

  describe "the deadline" do
    it "is five seconds in production" do
      expect(pdf_class.const_get(:DEADLINE_SECONDS)).to eq(5)
    end

    it "opens exactly one Timeout block, never one per stage" do
      allow(Timeout).to receive(:timeout).and_call_original
      inspect_pdf(pdf)

      expect(Timeout).to have_received(:timeout).once
    end

    it "bounds successful result construction and recovers without the count" do
      with_deadline(0.5)
      inside_deadline = false
      allow(Timeout).to receive(:timeout).and_wrap_original do |original, *args, &block|
        original.call(*args) do
          inside_deadline = true
          block.call
        ensure
          inside_deadline = false
        end
      end
      allow(handler).to receive(:readable).and_wrap_original do |original, *args|
        sleep 5 if inside_deadline
        original.call(*args)
      end

      inspection = inspect_pdf(pdf)
      expect([inspection.parse_status, inspection.meta])
        .to eq(["ok", { "version" => "1.4" }])
    end

    # A `/Prev` pointing at its own xref offset used to loop forever;
    # eikogram-pdf 0.8.13 breaks the cycle itself. The deadline still has
    # to bound a delegate open that never returns, so simulate that.
    it "returns failed on a document the delegate never finishes opening" do
      path = pdf
      allow(Eikogram::Pdf::Document).to receive(:open) { sleep 5 }

      with_deadline(0.4)
      inspection = inspect_pdf(path)
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.issues.first.code).to eq("pdf.timeout")
    end

    # Each stage blocks on its own rather than racing real work against a
    # short clock, which on a loaded machine reports "failed" and flakes.
    it "reports failed when it expires before the structure gate passes" do
      with_deadline(0.2)
      allow(handler).to receive(:structure_gate) { sleep 5 }

      expect(inspect_pdf(pdf).issues.first.code).to eq("pdf.timeout")
    end

    it "reports failed when it expires during the tempfile write or header read" do
      with_deadline(0.2)
      path = pdf
      allow_any_instance_of(Claricle::Image).to receive(:with_path) { sleep 5 }
      expect(inspect_pdf(path).issues.first.code).to eq("pdf.timeout")
    end

    # The delegate is loaded BEFORE the clock starts. With the require
    # inside the block, a deadline expiring during it left `Eikogram::Pdf`
    # undefined and the next line raised a raw `NameError` -- measured,
    # escaping `inspection` entirely rather than reporting anything. The
    # deadline is there to bound reading an untrusted FILE, and loading
    # our own dependency is fixed work that no input controls.
    #
    # Asserted as ORDER, not by racing a slow require against a short
    # clock. That race is what this file's own comment below warns
    # against, and it was passing only because ~40 earlier examples had
    # already warmed pdfrb: a cold first inspection costs 201 ms against
    # the 50 ms deadline it used.
    it "loads the delegate before the deadline starts, not inside it" do
      order = []
      # The handler loads its delegate through the private Compat helper
      # (a worker Ractor cannot `require` before Ruby 3.4); instrument that
      # call and the stdlib Timeout it wraps the work with.
      compat = Claricle.const_get(:Compat, false)
      allow(compat).to receive(:require_delegate).and_wrap_original do |original, name|
        order << :require if name == "eikogram-pdf"
        original.call(name)
      end
      allow(Timeout).to receive(:timeout).and_wrap_original do |original, *args, &block|
        order << :timeout
        original.call(*args, &block)
      end

      expect(inspect_pdf(pdf).parse_status).to eq("ok")
      expect(order).to eq(%i[require timeout])
    end

    # The settled version is the flag: set means the deadline expired
    # reading an OPTIONAL field, so the answer stays "ok" with the count
    # omitted rather than discarding a structure that was read.
    it "reports ok with no count when it expires at the count read" do
      with_deadline(0.2)
      allow(handler).to receive(:count_read) { sleep 5 }

      inspection = inspect_pdf(pdf)
      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta).to eq("version" => "1.4")
    end

    # The version is the higher of the header and the Catalog's
    # `/Version`, so an expiry inside that read leaves only half the
    # answer. The structure gate has already passed here, which is
    # exactly the case the old node flag called recoverable: it reported
    # "ok" and published the header's 1.4 for a file whose Catalog says
    # 1.7. A lower version presented as a good read is worse than a
    # "failed", so both halves are asserted -- the status alone would not
    # have caught the wrong number.
    # The warm-up is what makes this example MEAN anything, and it is not
    # tidiness. pdfrb is required lazily inside the timed section, and that
    # first require costs 0.190s against a 0.001s warm inspection -- measured
    # on this fixture. So an unwarmed run at `with_deadline(0.2)` was racing
    # the require, not the version read: the deadline fired before
    # `structure_gate` had set `progress.node`, both the old code and the new
    # reported `failed`, and the example passed against the very code it
    # exists to catch. `mutation-check.sh` said STAYED GREEN and was right.
    #
    # Warmed, the old code answers `ok` with the header's "1.4" at every
    # deadline down to 0.05 -- a 200x margin rather than a coin flip -- which
    # is the wrong-version-as-a-good-read this reports `failed` for.
    it "reports failed when it expires while reading the catalog version" do
      inspect_pdf(pdf) # pay the delegate's lazy require outside the deadline

      with_deadline(0.2)
      allow(handler).to receive(:catalog_version) { sleep 5 }
      path = pdf(objects: objects(cat: "<< /Type /Catalog /Pages 2 0 R /Version /1.7 >>"))

      inspection = inspect_pdf(path)

      # Asserted separately and in this order so a regression NAMES itself.
      # The pre-fix defect is `ok` plus the header's "1.4", and the paired
      # form said `undefined method 'code' for nil` instead -- true, useless,
      # and pointing at the spec rather than at the handler. `map(&:code)` is
      # nil-safe, so the third row reads `[] != ["pdf.timeout"]`.
      expect(inspection.parse_status).to eq("failed")
      expect(inspection.meta.to_h["version"]).to be_nil
      expect(inspection.issues.map(&:code)).to eq(["pdf.timeout"])
    end
  end

  # Through `constants`, which is the one check that discriminates.
  # Writing out `Claricle::Handlers::Pdf::VersionGate` raises on
  # `Handlers`, which is private itself, so that spelling passes with
  # every one of these PUBLIC; `const_get` ignores privacy outright; and
  # `module_eval` runs inside the module, where a private constant is
  # legitimately visible. `private_constant` removes the name from
  # `constants`, so an empty list is the assertion.
  #
  # The fetch above is a SECOND, narrower guarantee, and the difference
  # matters: `constants(false)` catches ANY constant going public,
  # named here or not, but only the names actually listed are protected
  # from being deleted outright. So the list has to be maintained -- it
  # has been missed twice already, once for the four `*_CODE` constants
  # and once for `VERSION_TOKEN` when the version comparison landed.
  it "keeps its helpers and its tuning constants private" do
    %i[VersionGate CrDocumentOpening Resolver MetadataGate Progress DEADLINE_SECONDS HEADER_SCAN_BYTES
       MAX_PAGE_COUNT MAX_DECOMPRESSED_BYTES DECODE_CONFIG DECODE_LIMIT_MARKER MESSAGES VERSION_TOKEN
       HEADER_CODE OPEN_CODE STRUCTURE_CODE TIMEOUT_CODE BOUND_CODE]
      .each { |name| expect(pdf_class.const_get(name, false)).not_to be_nil, name.to_s }

    expect(pdf_class.constants(false)).to be_empty
  end

  it "keeps the CR line reader private to the handlers namespace" do
    handlers = Claricle.const_get(:Handlers)

    expect(handlers.const_get(:UniversalLineReader, false)).not_to be_nil
    expect(handlers.constants(false)).not_to include(:UniversalLineReader)
  end

  # The fixtures are the evidence for every example above, so a typo in
  # an override is not a small thing: the builder used to merge the
  # unknown key and hand back the VALID baseline, and the example passed
  # while checking nothing it meant to check.
  describe "the fixture builders" do
    it "refuses a keyword that is not one of its parts" do
      [PdfBuilder, PdfObjstmBuilder].each do |builder|
        expect { builder.document(nosuchpart: "x") }
          .to raise_error(ArgumentError, /nosuchpart/), builder.to_s
      end
    end

    it "still builds the baseline from its real parts" do
      expect(inspect_pdf(pdf(first_line: "%PDF-1.6")).meta["version"]).to eq("1.6")
      expect(inspect_pdf(objstm(root: "1 0 R")).parse_status).to eq("ok")
    end
  end

  describe "what it refuses to swallow" do
    # Stage B, not stage A. A handler that wrote `rescue StandardError`
    # inside `guarded` would still pass an Interrupt-from-open example,
    # because Interrupt is not a StandardError. This is the example that
    # pins the allowlist as not too BROAD.
    it "propagates an off-allowlist StandardError raised inside the gate" do
      klass = Class.new(StandardError)
      allow(handler).to receive(:structure_gate).and_raise(klass, "not ours")

      expect { inspect_pdf(pdf) }.to raise_error(klass, "not ours")
    end

    it "propagates an Interrupt from the delegate's open" do
      allow(Eikogram::Pdf::Document).to receive(:open).and_raise(Interrupt)

      expect { inspect_pdf(pdf) }.to raise_error(Interrupt)
    end

    # The allowlist is for the DELEGATE, not for this handler. Each of
    # these classes is on the list, and each is raised by the handler's
    # own stage rather than by pdfrb -- a bug, which must crash instead
    # of being reported as a corrupt PDF. `guarded` used to wrap whole
    # methods and the open rescue used to cover the whole block, so all
    # three answered "failed" and the bug stayed hidden.
    it "propagates an allowlisted error raised by its own stages" do
      { count_read: NoMethodError, catalog_version: TypeError,
        structure_gate: ArgumentError }.each do |stage, klass|
        allow(handler).to receive(stage).and_raise(klass, "our bug")

        expect { inspect_pdf(pdf) }.to raise_error(klass, "our bug"), stage.to_s
      end
    end

    # An indirect /Root resolving to a scalar made `typed` call
    # `7[](:Type)`. The TypeError was Claricle's own and was swallowed as
    # if pdfrb had refused the file. The answer is the same "failed"; the
    # shape check is what makes it deliberate, so nothing is rescued.
    it "refuses a /Root resolving to a scalar without rescuing anything" do
      path = pdf(objects: objects(cat: "<< /Type /Catalog /Pages 2 0 R >>",
                                  extra: [[4, 0, "7"]]),
                 trailer: "<< /Size 5 /Root 4 0 R >>")

      caught = recording_handler.last
      expect(inspect_pdf(path).parse_status).to eq("failed")
      expect(caught).to be_empty
    end

    # A file that is simply gone is not an unreadable PDF, so reporting
    # "failed" would claim something untrue.
    it "propagates ENOENT for a file deleted after the header read" do
      path = pdf
      allow(File).to receive(:open).and_call_original
      allow(File).to receive(:open).with(path, "rb").and_wrap_original do |original, *args, &blk|
        original.call(*args, &blk).tap { FileUtils.rm_f(path) }
      end

      expect { inspect_pdf(path) }.to raise_error(Errno::ENOENT)
    end
  end

  describe "the inspection it hands back" do
    # One code per cause, each driven by a fixture from its own cause. A
    # single shared code would let three of these pass while describing
    # the wrong thing.
    it "pins each issue code and message to its own cause" do
      causes = {
        "pdf.header_unreadable" =>
          ["PDF header is not a valid version declaration", pdf(first_line: "%PDF-x.y")],
        "pdf.unreadable" =>
          ["PDF could not be opened", pdf(trailer: trailer_with("/Prev 3 0 R"))],
        "pdf.structure_unreadable" =>
          ["PDF structure could not be read", pdf(objects: objects(cat: "<< /Type /Catalog >>"))]
      }
      causes.each do |code, (message, path)|
        issue = inspect_pdf(path).issues.first
        expect([issue.code, issue.message, issue.severity]).to eq([code, message, "error"])
      end
    end

    # The message carries the deadline it was built from, so the two
    # cannot drift. It is interpolated where the table is defined rather
    # than per call, so this asserts the PRODUCTION number -- changing
    # DEADLINE_SECONDS turns this red, which is the point.
    it "names the deadline in the timeout message" do
      with_deadline(0.2)
      allow(handler).to receive(:structure_gate) { sleep 5 }

      expect(inspect_pdf(pdf).issues.first.message)
        .to eq("PDF could not be read within 5 seconds")
    end

    # An expiry must not relabel a cause the run already reached. The
    # structure gate refuses here and the deadline then fires while
    # `with_path` is unwinding, with the node still nil.
    it "keeps a cause it already found when the deadline expires after it" do
      with_deadline(0.2)
      allow(handler).to receive(:structure_gate).and_return(nil)
      allow_any_instance_of(Claricle::Image).to receive(:with_path)
        .and_wrap_original do |original, *args, &block|
          original.call(*args, &block).tap { sleep 5 }
        end

      expect(inspect_pdf(pdf).issues.first.code).to eq("pdf.structure_unreadable")
    end

    it "round-trips through to_json on both branches" do
      ok = JSON.parse(inspect_pdf(pdf).to_json)
      expect(ok).to eq("format" => "pdf", "parse_status" => "ok",
                       "meta" => { "version" => "1.4", "pages" => 1 }, "issues" => [])

      failed = JSON.parse(inspect_pdf(raw_pdf("")).to_json)
      expect(failed).to eq(
        "format" => "pdf", "parse_status" => "failed",
        "issues" => [{ "severity" => "error", "code" => "pdf.header_unreadable",
                       "message" => "PDF header is not a valid version declaration" }]
      )
    end

    it "inspects a content-born PDF identically to a path-born one" do
      path = pdf
      born = Claricle::Image.from_content(File.binread(path), format: :pdf)

      expect(handler.inspection(born).to_json).to eq(inspect_pdf(path).to_json)
    end
  end

  def trailer_with(extra) = "<< /Size 4 /Root 1 0 R #{extra} >>"

  def nested_array = "#{"[" * nesting}#{"]" * nesting}"

  def deep_trailer_pdf
    pdf(trailer: trailer_with("/D #{nested_array}"))
  end

  # The offset is read from a document built with the default trailer.
  # Adding `/Prev` cannot move it, because the trailer sits after the
  # xref table it points at.
  def prev_cycle_pdf
    pdf(trailer: trailer_with("/Prev #{PdfBuilder.document[/startxref\n(\d+)/, 1]}"))
  end

  def open_failures
    { huge_startxref: [pdf(startxref: 2**70), RangeError],
      prev_indirect: [pdf(trailer: trailer_with("/Prev 3 0 R")), TypeError],
      prev_negative: [pdf(trailer: trailer_with("/Prev -1")), Errno::EINVAL],
      bad_predictor_xref: [objstm(
        xref_extra: " /DecodeParms << /Predictor 12 /Columns -1 >>"
      ), Eikogram::Pdf::FilterError],
      filter_error_xref: [objstm(xref_data: "not flate data at all"), Eikogram::Pdf::FilterError] }
  end

  def open_raised_by(path)
    Eikogram::Pdf::Document.open(path, &:trailer)
    nil
  rescue StandardError, SystemStackError => e
    e.class
  end

  def bare_count(path)
    Eikogram::Pdf::Document.open(path) { |doc| doc.object(bare_pages(doc).value[:Count])&.value }
  end

  def bare_count_raise(path)
    bare_count(path)
    nil
  rescue StandardError, SystemStackError => e
    e.class
  end

  # Every reference the handler actually handed to the delegate during
  # one inspection, recorded on the document instance rather than the
  # class, so nothing survives the example.
  def asked_of_delegate
    asked = []
    allow(Eikogram::Pdf::Document).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
      original.call(*args, **kwargs) { |doc| block.call(recording_objects(doc, asked)) }
    end
    asked
  end

  def recording_objects(document, asked)
    allow(document).to receive(:object).and_wrap_original do |inner, value|
      asked << value
      inner.call(value)
    end
    document
  end

  def bare_pages(doc)
    doc.object(doc.object(doc.trailer[:Root]).value[:Pages])
  end
end
