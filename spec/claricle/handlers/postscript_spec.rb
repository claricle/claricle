# frozen_string_literal: true

require "json"
require "eikogram-postscript"
require "tempfile"

RSpec.describe "Claricle PostScript handler" do
  let(:handler) { Claricle.const_get(:Handlers).const_get(:Postscript).new }

  def fixture(name)
    File.join(__dir__, "..", "..", "fixtures", "inspect", name)
  end

  def detector_fixture(name)
    File.join(__dir__, "..", "..", "fixtures", "detector", name)
  end

  def binary_eps(postscript, declared_length: postscript.bytesize,
                 preview: File.binread(detector_fixture("std.wmf")))
    header_bytes = 30
    postscript_offset = header_bytes + preview.bytesize
    preview_offset = preview.empty? ? 0 : header_bytes
    "\xC5\xD0\xD3\xC6".b +
      [postscript_offset, declared_length,
       preview_offset, preview.bytesize, 0, 0].pack("V6") +
      [0xFFFF].pack("v") + preview + postscript
  end

  # Explicit format throughout. Several fixtures deliberately cannot be
  # DETECTED -- an empty file and plain prose have no signature -- and
  # detection would raise before the handler ever ran.
  def inspect_ps(name, format: :eps)
    handler.inspection(
      Claricle::Image.from_content(File.binread(fixture(name)), format: format)
    )
  end

  describe "dimensions" do
    it "reads the bounding box" do
      expect(inspect_ps("basic.eps"))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # Subtraction, not urx/ury. A zero-origin fixture cannot tell the two
    # apart, since there both readings agree.
    it "subtracts a non-zero origin" do
      expect(inspect_ps("offset.eps"))
        .to have_attributes(width: 100.0, height: 50.0)
    end

    it "prefers the hires box when both are declared" do
      expect(inspect_ps("hires.eps"))
        .to have_attributes(width: 100.5, height: 50.25)
    end

    # The hires path must subtract too, rather than inheriting that only
    # from the integer path.
    it "subtracts a non-zero origin on the hires box" do
      expect(inspect_ps("hires_offset.eps"))
        .to have_attributes(width: 100.0, height: 50.0)
    end

    it "reads a file declaring only the hires box" do
      expect(inspect_ps("hires_only.eps"))
        .to have_attributes(width: 100.5, height: 50.25)
    end

    # A program need not declare a box. That is not a parse failure.
    it "leaves dimensions nil when no box is declared" do
      expect(inspect_ps("no_box.ps", format: :ps))
        .to have_attributes(width: nil, height: nil, parse_status: "ok")
    end

    it "is ok with nil dimensions for a bare header" do
      expect(inspect_ps("bare.ps", format: :ps))
        .to have_attributes(width: nil, height: nil, parse_status: "ok")
    end
  end

  describe "the signature gate" do
    # Eikogram::Postscript.parse succeeds on plain prose, so "the delegate did not
    # raise" means nothing here (D17). This example passes every other
    # test in this file for a handler wired to the parse alone.
    it "fails prose that the delegate parses cleanly" do
      expect(Eikogram::Postscript.parse(File.binread(fixture("garbage.ps")))).to be_truthy

      expect(inspect_ps("garbage.ps", format: :ps).parse_status).to eq("failed")
    end

    it "fails an empty file" do
      expect(inspect_ps("empty.ps", format: :ps).parse_status).to eq("failed")
    end

    # The whole four bytes, anchored at byte zero. `prefixed.ps`,
    # `leading_space.ps` and `leading_newline.ps` put a real `%!PS`
    # somewhere other than offset zero, and the last two are what makes
    # the anchor load-bearing: without them `lstrip.start_with?` passes.
    # `pdf_header.ps` is the other axis -- `%!PDF` shares three bytes
    # with the signature, so a shorter prefix compare reads it as
    # PostScript.
    %w[prefixed.ps pdf_header.ps leading_space.ps leading_newline.ps].each do |name|
      it "fails #{name}, which does not open with the signature" do
        expect(inspect_ps(name, format: :ps).parse_status).to eq("failed")
      end
    end

    # The gate cuts both ways. An unmatched brace parses, and D22 already
    # records that a clean parse says nothing about conformance -- so
    # rejecting it here would make inspect quietly mean conform.
    it "reports ok for structurally odd input the delegate accepts" do
      expect(inspect_ps("unmatched_brace.ps", format: :ps).parse_status).to eq("ok")
    end
  end

  describe "a DOS binary-preview EPS" do
    let(:postscript) do
      "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 100 50\n" \
        "%%Title: Wrapped\n%%EndComments\nshowpage\n"
    end

    %i[eps ps].each do |format|
      it "inspects wrapped content when labelled #{format}" do
        image = Claricle::Image.from_content(binary_eps(postscript), format: format)

        expect(handler.inspection(image))
          .to have_attributes(format: format.to_s, width: 100.0,
                              height: 50.0, parse_status: "ok")
      end
    end

    it "inspects the declared PostScript section from a detected path" do
      Tempfile.create(["binary_preview", ".eps"]) do |file|
        file.binmode
        file.write(binary_eps(postscript))
        file.flush

        result = handler.inspection(Claricle::Image.from_path(file.path))

        expect(result).to have_attributes(format: "eps", width: 100.0,
                                          height: 50.0, parse_status: "ok")
        expect(result.meta).to include("title" => "Wrapped")
      end
    end

    it "seeks to a declared section beyond the first probe" do
      wrapped = binary_eps(postscript, preview: "x".b * 16_384)

      Tempfile.create(["binary_preview_offset", ".eps"]) do |file|
        file.binmode
        file.write(wrapped)
        file.flush

        result = handler.inspection(Claricle::Image.from_path(file.path))

        expect(result).to have_attributes(width: 100.0, height: 50.0,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Wrapped")
      end
    end

    it "does not parse content beyond the declared PostScript section" do
      declared = "%!PS-Adobe-3.0 EPSF-3.0\n%%Title: Scoped\n"
      trailing = "%%BoundingBox: 0 0 999 999\n%%EndComments\n"
      image = Claricle::Image.from_content(binary_eps(declared) + trailing,
                                           format: :eps)

      result = handler.inspection(image)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).to include("title" => "Scoped")
      expect(result.meta).not_to have_key("bounding_box")
    end

    it "does not parse a path beyond the declared PostScript section" do
      declared = "%!PS-Adobe-3.0 EPSF-3.0\n%%Title: Scoped\n"
      trailing = "%%BoundingBox: 0 0 999 999\n%%EndComments\n"

      Tempfile.create(["binary_preview_length", ".eps"]) do |file|
        file.binmode
        file.write(binary_eps(declared) + trailing)
        file.flush

        result = handler.inspection(Claricle::Image.from_path(file.path))

        expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
        expect(result.meta).to include("title" => "Scoped")
        expect(result.meta).not_to have_key("bounding_box")
      end
    end

    it "requires the declared section to contain the complete signature" do
      wrapped = binary_eps("%!PS-Adobe-3.0\n%%EndComments\n", declared_length: 1)
      results = [handler.inspection(Claricle::Image.from_content(wrapped, format: :eps))]

      Tempfile.create(["binary_preview_short_section", ".eps"]) do |file|
        file.binmode
        file.write(wrapped)
        file.flush
        results << handler.inspection(Claricle::Image.from_path(file.path))
      end

      results.each do |result|
        expect(result.parse_status).to eq("failed")
        expect(result.issues.map(&:code)).to eq(["postscript.header_unreadable"])
      end
    end

    it "rejects a declared section extending beyond the source" do
      wrapped = binary_eps(postscript, declared_length: postscript.bytesize + 1)
      results = [handler.inspection(Claricle::Image.from_content(wrapped, format: :eps))]

      Tempfile.create(["binary_preview_long_section", ".eps"]) do |file|
        file.binmode
        file.write(wrapped)
        file.flush
        results << handler.inspection(Claricle::Image.from_path(file.path))
      end

      results.each do |result|
        expect(result.parse_status).to eq("failed")
        expect(result.issues.map(&:code)).to eq(["postscript.header_unreadable"])
      end
    end
  end

  describe "parse failures" do
    # These raise on the WHOLE file and are still "ok", because both
    # faults are in the body and the handler only parses the header.
    # parse_status means the metadata parsed, not that the PostScript
    # program is valid -- the same line D22 draws for conformance.
    {
      "lex_error.ps" => Eikogram::Postscript::LexError,
      "syntax_error.ps" => Eikogram::Postscript::SyntaxError
    }.each do |name, error|
      it "reports ok for #{name}, whose #{error} is in the body" do
        expect { Eikogram::Postscript.parse(File.binread(fixture(name))) }
          .to raise_error(error)
        expect(error).to be < Eikogram::Postscript::ParseError

        expect(inspect_ps(name, format: :ps))
          .to have_attributes(parse_status: "ok", width: 100.0, height: 50.0)
      end
    end

    # The allowlist stays around the header parse even though the body
    # can no longer reach it. It is not exercised by parsing the body on
    # purpose, and it is not broadened.
    # No real header reaches the allowlist under 0.2.0 -- the scoped
    # input is all comment tokens. The gemspec permits any 0.2.x, so the
    # guard is pinned by stubbing rather than left as an ancestry
    # assertion that exercises nothing.
    [Eikogram::Postscript::LexError, Eikogram::Postscript::SyntaxError].each do |error|
      it "reports failed when the header parse raises #{error}" do
        allow(Eikogram::Postscript).to receive(:parse).and_raise(error, "from the header")

        expect(inspect_ps("basic.eps").parse_status).to eq("failed")
      end
    end

    it "propagates an off-allowlist error" do
      allow(Eikogram::Postscript).to receive(:parse).and_raise(NoMethodError, "delegate defect")

      expect { inspect_ps("basic.eps") }.to raise_error(NoMethodError)
    end
  end

  describe "one handler, two formats" do
    it "reports the image's own format for eps" do
      expect(inspect_ps("basic.eps").format).to eq("eps")
    end

    # A genuine non-EPSF program, not the EPS bytes relabelled: reusing
    # them would not catch extraction wrongly gated on the EPSF field.
    it "reports the image's own format for ps" do
      expect(inspect_ps("plain.ps", format: :ps))
        .to have_attributes(format: "ps", width: 200.0, height: 120.0)
    end

    # Everything but the label, or the example passes for a handler that
    # relabels a failed inspection.
    it "reads the same bytes under either format" do
      as_eps = inspect_ps("basic.eps")
      as_ps = inspect_ps("basic.eps", format: :ps)

      expect([as_eps.format, as_ps.format]).to eq(%w[eps ps])
      expect(as_ps).to have_attributes(width: 100.0, height: 50.0,
                                       meta: as_eps.meta, parse_status: "ok")
    end

    # The failed constructor must not hardcode its format either.
    %i[eps ps].each do |format|
      it "reports #{format} on the failed branch too" do
        expect(inspect_ps("garbage.ps", format: format))
          .to have_attributes(format: format.to_s, parse_status: "failed")
      end
    end
  end

  describe "non-finite boxes" do
    # An endpoint that overflows outright. A HIRES box, because
    # `%%BoundingBox` takes integers and would refuse `1e9999` on
    # grammar alone, never reaching the finiteness check.
    it "leaves dimensions nil when an endpoint is infinite" do
      expect(inspect_ps("overflow_endpoint.ps", format: :ps))
        .to have_attributes(width: nil, height: nil, parse_status: "ok")
    end

    # Every endpoint finite, the computed width Infinity. An endpoint
    # check misses exactly this, and the array is still JSON-safe -- so
    # the dimension and the meta entry are decided separately.
    #
    # It has to be a HIRES box: `%%BoundingBox` takes integers, so
    # `-1e308` is not a legal coarse declaration and is refused before
    # the span is ever computed.
    it "leaves both dimensions nil while still carrying the box" do
      result = inspect_ps("overflow_width.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta["hires_bounding_box"])
        .to eq([-1.0e308, 0.0, 1.0e308, 10.0])
      expect { result.to_json }.not_to raise_error
    end

    # The hires box overflows on ONE axis. The whole coarse PAIR is
    # reported: taking width from the box whose height was refused would
    # give 10.0 x 50.0, a rectangle the file never declared.
    it "falls back to the whole coarse box, not one axis of it" do
      expect(inspect_ps("overflow_hires_axis.ps", format: :ps))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # Without this pair the fallback cannot be told from "hires is
    # simply ignored".
    it "leaves dimensions nil when the overflowing hires box stands alone" do
      expect(inspect_ps("overflow_hires_only.ps", format: :ps))
        .to have_attributes(width: nil, height: nil, parse_status: "ok")
    end

    it "serializes every non-finite case" do
      %w[overflow_endpoint.ps overflow_width.ps
         overflow_hires_axis.ps overflow_hires_only.ps].each do |name|
        expect { inspect_ps(name, format: :ps).to_json }.not_to raise_error
      end
    end
  end

  # The handler does no shape-checking on a box, because the delegate
  # rejects every malformed form itself. This pins that contract: if a
  # release ever hands back a three-element or non-numeric box, the
  # handler would raise instead of reporting nil, and this goes red
  # first.
  describe "what the delegate can return for a bounding box" do
    ["0 0 100", "0 0 100 50 7", "a b c d", "0 0 abc 50", "", "(atend)", "5"]
      .each do |declared|
      it "returns nil for %%BoundingBox: #{declared.inspect}" do
        source = "%!PS-Adobe-3.0\n%%BoundingBox: #{declared}\n%%EndComments\n"

        expect(Eikogram::Postscript.parse(source).header.bounding_box).to be_nil
      end
    end

    it "returns exactly four Floats for a readable box" do
      source = "%!PS-Adobe-3.0\n%%BoundingBox:  0   0   100   50  \n%%EndComments\n"
      box = Eikogram::Postscript.parse(source).header.bounding_box

      expect(box).to eq([0.0, 0.0, 100.0, 50.0])
      expect(box.map(&:class).uniq).to eq([Float])
    end
  end

  # The installed delegate currently returns only the two field classes
  # the handler supports. The behavioural examples below separately pin
  # that an unexpected future shape is refused rather than stringified.
  it "types the header fields it populates" do
    header = Eikogram::Postscript.parse(File.binread(fixture("basic.eps"))).header

    expect(header).to have_attributes(title: an_instance_of(String),
                                      creator: an_instance_of(String),
                                      creation_date: an_instance_of(String),
                                      language_level: an_instance_of(Integer))
  end

  {
    title: ["%%Title: Kept", "Kept", "title"],
    language_level: ["%%LanguageLevel: 2", "2", "language_level"]
  }.each do |field, (comment, rendered, key)|
    it "omits an unsupported #{field} object even when to_s agrees" do
      source = "%!PS-Adobe-3.0\n#{comment}\n%%EndComments\n"
      parsed = Eikogram::Postscript.parse(source)
      masquerader = Object.new
      masquerader.define_singleton_method(:to_s) { rendered }
      changed = parsed.with(
        header: parsed.header.with(**{ field => masquerader })
      )
      allow(Eikogram::Postscript).to receive(:parse).and_return(changed)

      result = handler.inspection(
        Claricle::Image.from_content(source, format: :ps)
      )

      expect(result.parse_status).to eq("ok")
      expect(result.meta).not_to have_key(key)
    end
  end

  # The handler parses the DSC header only. Everything it reports is
  # defined to live there, and everything that bites lives in the body.
  describe "the DSC header boundary" do
    # 0.2.0 applies every DSC token globally and lets later values
    # overwrite earlier ones, so this document reported its CHILD's
    # 10x20 / Inner. Scoping fixes it by construction.
    it "reads the outer header, not a nested document's" do
      full = Eikogram::Postscript.parse(File.binread(fixture("nested_document.ps"))).header
      expect(full).to have_attributes(bounding_box: [0.0, 0.0, 10.0, 20.0],
                                      title: "Inner")

      expect(inspect_ps("nested_document.ps", format: :ps))
        .to have_attributes(width: 200.0, height: 100.0, parse_status: "ok")
      expect(inspect_ps("nested_document.ps", format: :ps).meta)
        .to include("title" => "Outer")
    end

    # Both faults escape the allowlist on the whole file -- and
    # SystemStackError is not even a StandardError, so no list of the
    # delegate's own error classes could have held it. Scoping means
    # neither is ever reached.
    {
      "float_domain.ps" => "an operator that overflows",
      "deep_nesting.ps" => "3000 levels of nesting"
    }.each do |name, description|
      it "never reaches #{description} in the body" do
        expect { Eikogram::Postscript.parse(File.binread(fixture(name))) }
          .to raise_error(Exception)

        expect(inspect_ps(name, format: :ps))
          .to have_attributes(parse_status: "ok", width: 100.0, height: 50.0)
      end
    end

    # DSC ends the header at %%EndComments OR at the first line that is
    # not a header comment. Several fixtures reach that second rule; this
    # is the one where the header it has to keep is a real one, and where
    # the body past the boundary raises FloatDomainError if it is read.
    it "ends the header at the first non-comment line" do
      expect { Eikogram::Postscript.parse(File.binread(fixture("no_end_comments.ps"))) }
        .to raise_error(FloatDomainError)

      result = inspect_ps("no_end_comments.ps", format: :ps)

      expect(result).to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
      expect(result.meta).to include("title" => "No EndComments")
    end

    # `%X` continues the header for any printable non-whitespace `X`.
    # Vendor comments in this form appear in Adobe's own DSC examples,
    # and allowing only `%%` and `%!` dropped the whole header at the
    # first one -- the opposite over-correction to letting every `%` line
    # through.
    # DSC requires the character after `%` to be PRINTABLE. `[^ \t\r\n]`
    # also admitted NUL, ESC, VT, FF, DEL and high bytes, none of which
    # is a comment character -- so a control byte kept the header open
    # and a body box behind it was read.
    it "ends the header at a control byte after the percent" do
      result = inspect_ps("control_byte_comment.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil,
                                        parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    it "keeps reading the header past a %X vendor comment" do
      expect(inspect_ps("vendor_comment.ps", format: :ps))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # DSC makes `% `, `%\t` and a lone `%` implicit TERMINATORS -- they
    # are ordinary body comments, not header ones. Treating every `%`
    # line as header let a body box leak into the inspection.
    %w[body_comment.ps lone_percent.ps percent_tab.ps].each do |name|
      it "ends the header at #{name}'s body comment" do
        result = inspect_ps(name, format: :ps)

        expect(result).to have_attributes(width: nil, height: nil,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Outer")
        expect(result.meta).not_to have_key("bounding_box")
      end
    end

    # The sentinel is the whole line. `%%EndComments-Bogus` is an
    # ordinary comment, and treating it as the terminator silently
    # suppressed every header comment after it.
    it "does not mistake %%EndComments-Bogus for the sentinel" do
      expect(inspect_ps("endcomments_bogus.ps", format: :ps))
        .to have_attributes(width: 10.0, height: 20.0, parse_status: "ok")
    end

    # A vendor comment and a second box sit behind the CRLF sentinel, so
    # a sentinel that does not allow for the `\r` reads them: the
    # delegate then reports the body's 10x20, that disagrees with the
    # header's first declaration, and the box is refused. Without them
    # the next line is `showpage`, which ends the header on the
    # non-comment rule and gives the same answer either way.
    it "ends the header at CRLF boundaries too" do
      expect(inspect_ps("crlf_header.ps", format: :ps))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # `%%Begin<Something>` opens a section, and a section is never
    # header. `%%BeginData` declares the lines after it opaque, so the
    # `%%BoundingBox` inside one is bytes that happen to look like a
    # comment -- it was published as the page size.
    it "does not read a data section as header" do
      result = inspect_ps("begin_data.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # The same rule, costing a real box rather than inventing one. With
    # no `%%EndComments` the scan ran on into the child's header, where
    # the delegate's last-wins value became the CHILD's 10x20 -- which
    # disagreed with the outer first declaration, so the outer 200x100
    # was dropped. `nested_document.ps` cannot reach this: it has
    # `%%EndComments`, which stops the scan earlier for another reason.
    it "does not read a nested document's header as the outer one's" do
      full = Eikogram::Postscript.parse(File.binread(fixture("begin_document.ps"))).header
      expect(full.bounding_box).to eq([0.0, 0.0, 10.0, 20.0])

      expect(inspect_ps("begin_document.ps", format: :ps))
        .to have_attributes(width: 200.0, height: 100.0, parse_status: "ok")
    end

    # `%%?` is DSC's query prefix. A `%!PS-Adobe-3.0 Query` file opens
    # `%%?BeginVMStatus` straight after its header comments and never
    # writes `%%EndComments`, so a rule matching only `%%Begin` read the
    # query body as header and published its box.
    it "does not read a query section as header" do
      result = inspect_ps("query_section.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    it "keeps reading past an unknown query-shaped header comment" do
      source = "%!PS-Adobe-3.0\n%%?FutureHeader\n" \
               "%%BoundingBox: 0 0 100 50\n%%Title: Kept\n%%EndComments\n"

      result = handler.inspection(
        Claricle::Image.from_content(source, format: :ps)
      )

      expect(result).to have_attributes(width: 100.0, height: 50.0,
                                        parse_status: "ok")
      expect(result.meta).to include("title" => "Kept")
    end

    it "ends the header at an end-query construct" do
      source = "%!PS-Adobe-3.0 Query\n%%Title: Kept\n" \
               "%%?EndVMStatus: Unknown\n%%BoundingBox: 0 0 100 50\n"

      result = handler.inspection(
        Claricle::Image.from_content(source, format: :ps)
      )

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).to include("title" => "Kept")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # `%%EOF` ends the document, so nothing behind it is header. This
    # published a box the file declares after its own end.
    it "does not read past %%EOF" do
      result = inspect_ps("eof_comment.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # `%%Page` opens the body and `%%Trailer` opens the trailer. Here
    # the cost is the other way round: reading past either one let the
    # body's 10x20 become the delegate's last-wins value, which then
    # disagreed with the header's own first declaration and took the
    # real box down with it.
    %w[page_comment.ps trailer_comment.ps].each do |name|
      it "keeps the header box declared before #{name}'s boundary" do
        expect(inspect_ps(name, format: :ps))
          .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
      end
    end

    # `%%Pages` is a header comment and must survive the rule that ends
    # the header at `%%Page`. Its box is what shows it did.
    it "does not mistake %%Pages for the body's %%Page" do
      expect(inspect_ps("two_arg_pages.ps", format: :ps))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # `%%EndProlog` closes a section that may never have been opened --
    # DSC allows it alone for an empty prolog -- so it is the one
    # `%%End` form reachable while the header is still being read.
    # Reading past it made the body's 10x20 and "Body" the delegate's
    # last-wins values, and both real header values were dropped for
    # disagreeing with them.
    it "keeps the header declared before %%EndProlog" do
      result = inspect_ps("end_prolog.ps", format: :ps)

      expect(result).to have_attributes(width: 200.0, height: 100.0,
                                        parse_status: "ok")
      expect(result.meta).to include("title" => "Header")
    end

    # `%%IncludeResource` is a body comment and cannot appear in a
    # header. Reading past it published a body box as the page size.
    it "does not read past %%IncludeResource" do
      result = inspect_ps("include_resource.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # The boundary keywords are whole words followed by a DSC delimiter.
    # A word-character suffix is only half the problem: `\b` treats the
    # `-` in `%%Page-Bogus` as a boundary, so an ordinary comment DSC
    # allows in a header ended the header and took everything behind it.
    # `%%EndComments-Bogus` is the same mistake on the other sentinel.
    it "does not mistake %%Page-Bogus for the body's %%Page" do
      result = inspect_ps("page_bogus.ps", format: :ps)

      expect(result).to have_attributes(width: 100.0, height: 50.0,
                                        parse_status: "ok")
      expect(result.meta).to include("title" => "Kept")
    end

    # DSC makes the colon PART of the keyword, so `%%EndComments: fake`
    # is not the bare sentinel and not any other DSC comment either.
    # `endcomments_bogus.ps` above pins the hyphen spelling; this pins
    # the colon one, which the same `Begin|End|Include` wildcard also
    # matched, as an `End<Comments>` closer that DSC never defines.
    it "does not mistake %%EndComments: for the sentinel" do
      result = inspect_ps("endcomments_colon.ps", format: :ps)

      expect(result).to have_attributes(width: 100.0, height: 50.0,
                                        parse_status: "ok")
      expect(result.meta).to include("title" => "Kept")
    end

    # `%%PageTrailer` has no delimiter between the two words, so neither
    # the `Page` nor the `Trailer` alternative matches it on its own --
    # each requires a delimiter immediately after. Left unrecognised, it
    # stayed inside the header, so BOTH boxes reached the delegate,
    # whose last-wins `10x20` then disagreed with the header's own first
    # declaration and took the real `100x50` down with it too.
    it "keeps the header box declared before %%PageTrailer's boundary" do
      expect(inspect_ps("page_trailer.ps", format: :ps))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # A DSC keyword's punctuation is PART of the keyword, and each of
    # these four spellings is a comment DSC does not define -- which a
    # reader must ignore, not act on. Matching a `Begin`/`End`/`Include`
    # STEM behind a delimiter that accepted "colon, whitespace or end of
    # line" for all of them read every one as the keyword it resembles,
    # ended the header on it, and discarded the box and title behind.
    #
    # Each fixture pairs with one above that must still END the header,
    # so the pair fails in opposite directions: `bare_page.ps` against
    # `page_comment.ps`, `trailer_colon.ps` against `trailer_comment.ps`,
    # `page_trailer_colon.ps` against `page_trailer.ps`, and
    # `begin_future.ps` against `begin_data.ps`. Only exact matching
    # satisfies both halves -- loosening the punctuation reddens these,
    # and dropping a name reddens those.
    {
      "begin_future.ps" => "%%BeginFuture:, which DSC does not define",
      "trailer_colon.ps" => "%%Trailer:, when %%Trailer takes no operands",
      "bare_page.ps" => "a bare %%Page, when %%Page requires operands",
      "page_trailer_colon.ps" => "%%PageTrailer:, which takes no operands"
    }.each do |name, description|
      it "keeps reading the header past #{description}" do
        result = inspect_ps(name, format: :ps)

        expect(result).to have_attributes(width: 100.0, height: 50.0,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Kept")
      end
    end

    {
      "%%BeginObject: illustration" => "BeginObject",
      "%%EndObject" => "EndObject",
      "%%BeginCustomColor: (Brand Blue)" => "BeginCustomColor",
      "%%EndCustomColor" => "EndCustomColor",
      "%%BeginProcessColor: Cyan" => "BeginProcessColor",
      "%%EndProcessColor" => "EndProcessColor"
    }.each do |boundary, name|
      it "ends the header at %%#{name}" do
        source = "%!PS-Adobe-3.0\n%%Title: Kept\n#{boundary}\n" \
                 "%%BoundingBox: 0 0 100 50\n%%EndComments\n"

        result = handler.inspection(
          Claricle::Image.from_content(source, format: :ps)
        )

        expect(result).to have_attributes(width: nil, height: nil,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Kept")
        expect(result.meta).not_to have_key("bounding_box")
      end
    end

    it "still ends the header at the existing %%BeginFeature boundary" do
      source = "%!PS-Adobe-3.0\n%%Title: Kept\n%%BeginFeature: *PageSize\n" \
               "%%BoundingBox: 0 0 100 50\n%%EndComments\n"

      result = handler.inspection(
        Claricle::Image.from_content(source, format: :ps)
      )

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).to include("title" => "Kept")
      expect(result.meta).not_to have_key("bounding_box")
    end
  end

  # The delegate's numbers are not evidence on their own. Its box grammar
  # accepts lexemes like `e`, `.` and `1..2`, then to_f turns them into
  # finite values -- so a box is published only when the delegate's four
  # Floats match the four operands of the FIRST declaration in the
  # header, each a well-formed DSC real.
  describe "boxes the delegate fabricates" do
    it "falls back to the coarse box when the hires one is fabricated" do
      hires = Eikogram::Postscript.parse(File.binread(fixture("fabricated_hires.ps")))
                                  .header.hires_bounding_box
      expect(hires).to eq([0.0, 0.0, 0.0, 0.0])

      expect(inspect_ps("fabricated_hires.ps", format: :ps))
        .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    end

    # Nothing to fall back to, so the answer is nil -- never the
    # fabricated zeroes, which would report a 0x0 page as a fact.
    it "publishes nothing when the only box is fabricated" do
      result = inspect_ps("fabricated_coarse.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # This is the case that disproved my own claim that the strict number
    # grammar was ceremony. `0x10` is not a DSC real, but Ruby's Float
    # reads it as 16.0 -- which AGREES with the delegate's value from the
    # SECOND declaration. A loosened grammar therefore publishes a box
    # built from a hex literal the file never legally declared.
    it "refuses a first declaration whose operand is not a DSC real" do
      header = Eikogram::Postscript.parse(File.binread(fixture("hex_first_box.ps"))).header
      expect(header.bounding_box).to eq([16.0, 0.0, 116.0, 50.0])
      expect(Float("0x10", exception: false)).to eq(16.0)

      result = inspect_ps("hex_first_box.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # First-occurrence precedence is not a box rule -- DSC applies it to
    # every header comment, and 0.2.0 is last-wins throughout.
    it "refuses a repeated %%Title rather than publishing the last" do
      header = Eikogram::Postscript.parse(File.binread(fixture("duplicate_title.ps"))).header
      expect(header.title).to eq("Second")

      expect(inspect_ps("duplicate_title.ps", format: :ps).meta)
        .not_to have_key("title")
    end

    # First-occurrence precedence is checked at every scalar field's own
    # call site, not only Title's -- Creator and CreationDate go through
    # the same `authoritative` textual branch.
    it "refuses a repeated %%Creator rather than publishing the last" do
      header = Eikogram::Postscript.parse(File.binread(fixture("duplicate_creator.ps"))).header
      expect(header.creator).to eq("Second")

      expect(inspect_ps("duplicate_creator.ps", format: :ps).meta)
        .not_to have_key("creator")
    end

    it "refuses a repeated %%CreationDate rather than publishing the last" do
      header = Eikogram::Postscript.parse(File.binread(fixture("duplicate_creation_date.ps"))).header
      expect(header.creation_date).to eq("2026-01-02")

      expect(inspect_ps("duplicate_creation_date.ps", format: :ps).meta)
        .not_to have_key("creation_date")
    end

    # Both declarations are well-formed DSC unsigned integers here,
    # unlike `underscored_level.ps` where the FIRST one is not -- so
    # this is the one fixture where `Dsc.unsigned(declared) == value`
    # is reached and has to reject on the VALUES actually differing.
    it "refuses a LanguageLevel whose two valid declarations differ" do
      header = Eikogram::Postscript.parse(File.binread(fixture("duplicate_language_level.ps"))).header
      expect(header.language_level).to eq(3)

      expect(inspect_ps("duplicate_language_level.ps", format: :ps).meta)
        .not_to have_key("language_level")
    end

    # DSC gives precedence to the FIRST repeated header comment; 0.2.0
    # keeps the last. Validating one declaration and publishing a value
    # that came from another is its own kind of wrong, so they have to
    # agree.
    it "refuses a box when the delegate reports a later declaration" do
      header = Eikogram::Postscript.parse(File.binread(fixture("duplicate_box.ps"))).header
      expect(header.bounding_box).to eq([0.0, 0.0, 999.0, 999.0])

      result = inspect_ps("duplicate_box.ps", format: :ps)

      expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
      expect(result.meta).not_to have_key("bounding_box")
    end

    # The two shapes where refusing a repeat is a DELIBERATE change, not
    # a consequence of the delegate disagreeing with itself.
    #
    # Both used to publish. The old rule was inferred from 0.2.0 being
    # last-wins, which only holds for repeats it RECOGNISES -- it does
    # not recognise `(atend)`, so it kept the earlier box and agreed
    # with itself, and `02` reads back as the same 2. So the header
    # contradicted itself and the handler published anyway.
    #
    # The rule is now stated rather than inferred: every declaration of
    # a comment must agree with the first, compared as the text the file
    # actually wrote. That is stricter than the old accident in exactly
    # these two shapes, and stricter here means nil rather than a value
    # the document states twice and differently. `parse_status` stays
    # "ok" -- a contradictory header is not an unreadable one.
    #
    # `%%LanguageLevel: 2` then `02` is the honest cost: those two mean
    # the same integer, and only the spelling differs. Comparing text
    # rather than each field's own semantics is what makes ONE rule
    # cover all six comments; teaching this the numeric/textual split
    # would restate `agrees?`'s knowledge in a second place.
    {
      "a box declared concretely and then deferred" =>
        ["%%BoundingBox: 0 0 100 50", "%%BoundingBox: (atend)", "bounding_box"],
      "a LanguageLevel respelled rather than changed" =>
        ["%%LanguageLevel: 2", "%%LanguageLevel: 02", "language_level"]
    }.each do |description, (first, second, key)|
      it "refuses #{description}" do
        source = "%!PS-Adobe-3.0\n#{first}\n#{second}\n%%EndComments\n"

        result = handler.inspection(
          Claricle::Image.from_content(source, format: :ps)
        )

        expect(result.parse_status).to eq("ok")
        expect(result.meta).not_to have_key(key)
      end
    end
  end

  # The two box comments do not share a grammar.
  describe "coarse boxes take integers" do
    # DSC gives `%%BoundingBox` four INTEGERS; only `%%HiResBoundingBox`
    # takes reals. Applying real syntax to both published these.
    %w[real_coarse_box.ps exponent_coarse.ps].each do |name|
      it "refuses #{name}, whose coarse operands are not integers" do
        expect(Eikogram::Postscript.parse(File.binread(fixture(name))).header.bounding_box)
          .not_to be_nil

        result = inspect_ps(name, format: :ps)

        expect(result).to have_attributes(width: nil, height: nil,
                                          parse_status: "ok")
        expect(result.meta).not_to have_key("bounding_box")
      end
    end

    it "still accepts a real hires box" do
      expect(inspect_ps("hires_only.eps"))
        .to have_attributes(width: 100.5, height: 50.25)
    end
  end

  # DSC orders the box lower-left then upper-right, so a reversed one is
  # malformed rather than merely flipped -- unlike PDF, which permits
  # either diagonal pair. Measured, this published -100.0 x -50.0.
  it "refuses a reversed box rather than reporting negative dimensions" do
    result = inspect_ps("reversed_box.ps", format: :ps)

    expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
    expect(result.meta["bounding_box"]).to eq([100.0, 50.0, 0.0, 0.0])
  end

  # DSC allows `%%+` after ANY structuring comment, boxes included. The
  # continuation guard covered the scalar fields first; a continued box
  # truncates exactly the same way.
  it "omits a bounding box whose declaration is continued by %%+" do
    header = Eikogram::Postscript.parse(File.binread(fixture("continued_box.ps"))).header
    expect(header.bounding_box).to eq([0.0, 0.0, 100.0, 50.0])

    result = inspect_ps("continued_box.ps", format: :ps)

    expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
    expect(result.meta).not_to have_key("bounding_box")
  end

  # A `%%+` line continues the comment above it. 0.2.0 leaves the first
  # fragment in the field and puts the rest in `custom`, so publishing
  # the field reports a truncated value as a complete one.
  it "omits a field whose declaration is continued by %%+" do
    header = Eikogram::Postscript.parse(File.binread(fixture("continued_title.ps"))).header
    expect(header.title).to eq("First part")

    result = inspect_ps("continued_title.ps", format: :ps)

    expect(result.meta).not_to have_key("title")
    expect(result).to have_attributes(width: 100.0, parse_status: "ok")
  end

  # `%%LanguageLevel: 02` is a valid unsigned integer and 0.2.0 reads it
  # as 2, but "02" != "2", so a textual comparison suppressed a
  # correctly-read value. Numeric fields are compared semantically.
  it "accepts a zero-padded LanguageLevel" do
    expect(inspect_ps("padded_level.ps", format: :ps).meta)
      .to include("language_level" => 2)
  end

  describe "a deferred bounding box" do
    %i[content path].each do |origin|
      it "resolves the dimensions from the trailer for a #{origin}-born image" do
        image = if origin == :path
                  Claricle::Image.from_path(fixture("atend_box.ps"))
                else
                  Claricle::Image.from_content(File.binread(fixture("atend_box.ps")), format: :ps)
                end
        result = handler.inspection(image)

        expect(result).to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
        expect(result.meta).to include("bounding_box" => [0.0, 0.0, 100.0, 50.0])
      end
    end

    it "still uses a concrete hires box beside it" do
      expect(inspect_ps("atend_with_hires.ps", format: :ps))
        .to have_attributes(width: 100.5, height: 50.25, parse_status: "ok")
    end

    it "ignores boxes in nested documents and data sections" do
      binary = "%%Trailer\n%%BoundingBox: 0 0 60 70\n"
      source = "%!PS-Adobe-3.0\n%%BoundingBox: (atend)\n%%EndComments\n" \
               "%%BeginDocument: child\n%!PS-Adobe-3.0\n%%Trailer\n" \
               "%%BoundingBox: 0 0 10 20\n%%EndDocument\n" \
               "%%BeginData: 2 ASCII Lines\n%%Trailer\n%%BoundingBox: 0 0 30 40\n%%EndData\n" \
               "%%BeginData: #{binary.bytesize} Binary Bytes\n#{binary}%%EndData\n" \
               "%%Trailer\n%%BoundingBox: 0 0 100 50\n%%EOF\n"

      result = handler.inspection(Claricle::Image.from_content(source, format: :ps))

      expect(result).to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
      expect(result.meta).to include("bounding_box" => [0.0, 0.0, 100.0, 50.0])
    end
  end

  describe "metadata" do
    it "carries the header comments the delegate populates" do
      expect(inspect_ps("basic.eps").meta).to eq(
        "bounding_box" => [0.0, 0.0, 100.0, 50.0],
        "title" => "Baseline figure",
        "creator" => "claricle specs",
        "creation_date" => "2026-08-20",
        "language_level" => 2
      )
    end

    it "carries both boxes when both are declared" do
      expect(inspect_ps("hires.eps").meta).to include(
        "bounding_box" => [0.0, 0.0, 100.0, 50.0],
        "hires_bounding_box" => [0.0, 0.0, 100.5, 50.25]
      )
    end

    it "carries equal box values without sharing the delegate's arrays" do
      delegate_header = nil
      carried_meta = nil
      allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, source|
        original.call(source).tap { |program| delegate_header = program.header }
      end
      allow(Claricle::Models::Inspection).to receive(:new)
        .and_wrap_original do |original, **attributes|
          carried_meta = attributes.fetch(:meta)
          original.call(**attributes)
        end

      result = inspect_ps("hires.eps")

      expect(result).to be_frozen
      {
        "bounding_box" => :bounding_box,
        "hires_bounding_box" => :hires_bounding_box
      }.each do |key, reader|
        carried = carried_meta.fetch(key)
        delegated = delegate_header.public_send(reader)
        expected = delegated.dup
        expect(carried).to eq(delegated)
        expect(carried).not_to be(delegated)

        delegated << 999.0
        expect(carried).to eq(expected)
      end
    end

    # epsf is never populated, even for a genuine EPSF header, so a nil
    # would read as "the document did not declare it" when the truth is
    # "the delegate does not report it".
    it "omits epsf, which the delegate never populates" do
      header = Eikogram::Postscript.parse(File.binread(fixture("basic.eps"))).header
      expect(header.epsf).to be(false)

      expect(inspect_ps("basic.eps").meta).not_to have_key("epsf")
    end

    # The page fields are populated ONLY by the two-argument form. That
    # asymmetry is why they are omitted rather than merely absent: a
    # consumer would see a count for some files and nil for others with
    # no way to tell which case it was in.
    it "omits the page fields even when the delegate populates them" do
      header = Eikogram::Postscript.parse(File.binread(fixture("two_arg_pages.ps"))).header
      expect(header).to have_attributes(page_count: 3, pages: 1)

      meta = inspect_ps("two_arg_pages.ps", format: :ps).meta
      expect(meta).not_to have_key("page_count")
      expect(meta).not_to have_key("pages")
    end

    it "gets nil page fields from the one-argument form" do
      header = Eikogram::Postscript.parse(File.binread(fixture("one_arg_pages.ps"))).header

      expect(header).to have_attributes(page_count: nil, pages: nil)
    end

    # custom is the UNRECOGNISED-comment bucket, keyed by the whole
    # comment text. The one-argument %%Pages lands there precisely
    # because the delegate could not interpret it -- the two-argument
    # form, which it does understand, leaves custom empty. So it is a
    # record of what the parser failed to read, wearing a Hash, and
    # forwarding it would put that shape into meta.
    it "omits custom, which collects the comments it could not read" do
      unread = Eikogram::Postscript.parse(File.binread(fixture("one_arg_pages.ps"))).header
      understood = Eikogram::Postscript.parse(File.binread(fixture("two_arg_pages.ps"))).header

      expect(unread.custom).to eq("Pages: 3" => true)
      expect(understood.custom).to be_empty

      expect(inspect_ps("one_arg_pages.ps", format: :ps).meta).not_to have_key("custom")
    end

    it "omits keys the file does not declare" do
      expect(inspect_ps("bare.ps", format: :ps).meta).to eq({})
    end
  end

  describe "string safety" do
    # JSON safety, not encoding validity. File.binread gives ASCII-8BIT,
    # where valid_encoding? is true for any bytes at all while to_json
    # still raises -- so a content-born-only example passes an
    # implementation using that check.
    %i[content path].each do |origin|
      it "omits a non-UTF-8 title, #{origin}-born" do
        image = if origin == :path
                  Claricle::Image.from_path(fixture("bad_title.eps"))
                else
                  Claricle::Image.from_content(File.binread(fixture("bad_title.eps")),
                                               format: :eps)
                end

        result = handler.inspection(image)

        expect(result.meta).not_to have_key("title")
        expect(result.meta).to include("creator" => "still fine")
        expect { result.to_json }.not_to raise_error
      end
    end

    # A title that IS valid UTF-8 still arrives tagged ASCII-8BIT from a
    # path. json 2.21 serializes that while warning it will raise in
    # json 3.0, so the value carried is the UTF-8 dup.
    it "carries a valid title tagged UTF-8, not binary" do
      image = Claricle::Image.from_path(fixture("utf8_title.eps"))

      title = handler.inspection(image).meta["title"]

      expect(title).to eq("café notes")
      expect(title.encoding).to eq(Encoding::UTF_8)
    end
  end

  it "reads DSC comments from a CR-only file" do
    expect(Eikogram::Postscript.parse(File.binread(fixture("cr_only.ps"))).header.bounding_box)
      .to be_nil

    expect(inspect_ps("cr_only.ps", format: :ps))
      .to have_attributes(width: 10.0, height: 10.0, parse_status: "ok")
  end

  # The first-declaration check has to find lines the way DSC does, not
  # the way Ruby's `^` does. `^` starts a line only after LF, so in a
  # file mixing CR and LF it walked past the CR-delimited first box onto
  # the second -- where it agreed with the delegate's last-wins value and
  # published 100.0 x 200.0, a box that was not the file's first.
  it "refuses a box whose first declaration is CR-delimited" do
    header = Eikogram::Postscript.parse(File.binread(fixture("mixed_endings.ps"))).header
    expect(header.bounding_box).to eq([0.0, 0.0, 100.0, 200.0])

    result = inspect_ps("mixed_endings.ps", format: :ps)

    expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
    expect(result.meta).not_to have_key("bounding_box")
  end

  # `String#strip` is wider than DSC, which admits only space and tab:
  # it also removes NUL, VT and FF. Stripping first handed the anchored
  # grammar a clean `0 0 100 50` and published a box from a declaration
  # ending in a byte DSC does not allow.
  it "refuses a box declaration padded with a NUL" do
    header = Eikogram::Postscript.parse(File.binread(fixture("nul_padded_box.ps"))).header
    expect(header.bounding_box).to eq([0.0, 0.0, 100.0, 50.0])

    result = inspect_ps("nul_padded_box.ps", format: :ps)

    expect(result).to have_attributes(width: nil, height: nil, parse_status: "ok")
    expect(result.meta).not_to have_key("bounding_box")
  end

  # `%%LanguageLevel` takes an unsigned integer, and Ruby's `Integer` is
  # wider than that. `Integer("2_0", 10)` is 20, so the first
  # declaration agreed with a value the delegate had read from the
  # SECOND one -- the wrong `hex_first_box.ps` records for boxes,
  # reached through a different conversion. The box in the same file
  # still comes through, so the level alone is what this refuses.
  it "refuses a LanguageLevel whose first declaration is not DSC syntax" do
    header = Eikogram::Postscript.parse(File.binread(fixture("underscored_level.ps"))).header
    expect(header).to have_attributes(language_level: 20,
                                      custom: { "LanguageLevel: 2_0" => true })
    expect(Integer("2_0", 10, exception: false)).to eq(20)

    result = inspect_ps("underscored_level.ps", format: :ps)

    expect(result.meta).not_to have_key("language_level")
    expect(result).to have_attributes(width: 100.0, parse_status: "ok")
  end

  # A delegate limitation, recorded rather than worked around. DSC wraps
  # a text argument in parentheses and 0.2.0 hands that form back
  # verbatim, so that is what reaches `meta`. Decoding it here would
  # make inspect report something the parser never saw, and the same
  # file would inspect and conform differently -- the line `cr_only.ps`
  # already draws. If 0.2.0 ever decodes the form, this goes red.
  it "carries a parenthesized title exactly as the delegate read it" do
    expect(Eikogram::Postscript.parse(File.binread(fixture("parenthesized_title.ps")))
                     .header.title).to eq("(Draft)")

    expect(inspect_ps("parenthesized_title.ps", format: :ps).meta)
      .to include("title" => "(Draft)")
  end

  describe "the complete inspection" do
    it "is pinned exactly on the ok branch" do
      expect(inspect_ps("offset.eps")).to have_attributes(
        format: "eps", width: 100.0, height: 50.0,
        dpi: nil, color_space: nil, parse_status: "ok", issues: []
      )
    end

    it "is pinned exactly on the failed branch" do
      result = inspect_ps("garbage.ps", format: :ps)

      expect(result).to have_attributes(
        format: "ps", width: nil, height: nil, dpi: nil,
        color_space: nil, meta: nil, parse_status: "failed"
      )
      expect(result.issues.map { |i| [i.severity, i.code, i.message] }).to eq(
        [["error", "postscript.header_unreadable",
          "PostScript header could not be read"]]
      )
    end
  end

  # The delegate takes a String, so there is no path round-trip to make.
  # An `eq` on the bytes handed to it cannot prove that alone: a fresh
  # `File.binread(image.path)` would return the same bytes and pass it
  # too. `not_to receive(:binread)` is what actually rules a re-read
  # out, since `with_source` opens the path itself rather than going
  # through `#content`.
  it "parses the image's own content without touching the path" do
    image = Claricle::Image.from_path(fixture("basic.eps"))
    content = image.content
    seen = []

    allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, arg|
      seen << arg
      original.call(arg)
    end
    expect(image).not_to receive(:with_path)
    expect(File).not_to receive(:binread)

    handler.inspection(image)

    expect(content.encoding).to eq(Encoding::BINARY)
    expect(seen.length).to eq(1)
    # The exact header prefix: basic.eps declares no comment the handler
    # filters out, so the bytes handed to the delegate match it exactly.
    expect(seen.first).to eq(content[0, content.index("%%EndComments") + 14])
    expect(content).to end_with("showpage\n")
  end

  # LF-only input cannot catch a normalisation that only fires on CR --
  # collapsing CRLF to LF before parsing would still read the SAME box
  # from crlf_header.ps, since the value itself does not depend on the
  # line ending. This pins the same byte-for-byte handoff on a
  # CRLF-terminated header, which the LF-only example above cannot.
  it "hands the delegate the header's own CRLF bytes, unchanged" do
    image = Claricle::Image.from_path(fixture("crlf_header.ps"))
    content = image.content
    seen = []

    allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, arg|
      seen << arg
      original.call(arg)
    end

    handler.inspection(image)

    expect(seen.first)
      .to eq(content[0, content.index("%%EndComments") + "%%EndComments\r\n".bytesize])
  end

  # 0.2.0 merges every comment it does not recognise into a growing
  # `custom` hash and duplicates it on each merge -- quadratic in the
  # number of such comments. Comments this handler never reads must
  # never reach the delegate at all.
  it "filters comments the handler does not consume before parsing" do
    source = "%!PS-Adobe-3.0\n%%For: someone\n%%BoundingBox: 0 0 100 50\n" \
             "%%Title: Kept\n%%EndComments\n"
    seen = []
    allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, arg|
      seen << arg
      original.call(arg)
    end

    result = handler.inspection(Claricle::Image.from_content(source, format: :ps))

    expect(seen.first).not_to include("For:")
    expect(result).to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
    expect(result.meta).to include("title" => "Kept")
  end

  # 0.2.0 does not attach a `%%+` continuation to whichever comment
  # preceded it -- measured, every one lands in `custom` regardless of
  # context, the same bucket an unrecognised comment does. Keeping a
  # continuation because the line above it was kept would reopen the
  # quadratic cost the filter above exists to close, this time behind a
  # single legitimate field DSC allows unboundedly many continuations
  # on.
  it "filters %%+ continuations out of the delegate's input" do
    # Title is genuinely continued here, so it is correctly omitted
    # regardless -- `continued_title.ps` already pins that rule. What
    # this pins is that the `%%+` line itself never reaches the
    # delegate, whether or not the field it follows is kept.
    source = "%!PS-Adobe-3.0\n%%Title: Kept\n%%+ more\n%%BoundingBox: 0 0 100 50\n%%EndComments\n"
    seen = []
    allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, arg|
      seen << arg
      original.call(arg)
    end

    result = handler.inspection(Claricle::Image.from_content(source, format: :ps))

    expect(seen.first).not_to include("%%+")
    expect(result).to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
  end

  # Naming the six comments the handler reads bounds the delegate's
  # input by NAME. It does not bound it by COUNT, and the count is what
  # 0.2.0 charges for: it merges each comment it cannot read into a
  # growing `custom` hash and duplicates that hash every time. So a
  # repeated whitelisted comment left the whole quadratic reachable, and
  # whether a line landed in `custom` turned on its VALUE, not its name.
  #
  # `%%BoundingBox: (atend)` is the shape that found it, and it is a
  # legitimate one: DSC defines `(atend)` to defer the box to the
  # trailer, this document supplies that trailer, every line is legal and
  # far inside DSC's 255-character limit, and repeated header comments
  # bind to the first. 0.2.0 simply does not recognise the form.
  #
  # The assertion is the PROPERTY, not the shape: what reaches the
  # delegate is a constant number of lines, so it cannot grow with the
  # header at all. That is what makes it cover the values nobody has
  # tried -- this filter never looks at a value.
  describe "what the delegate is handed" do
    def atend_document(count)
      lines = Array.new(count) do |i|
        # A unique run of spaces and tabs, so every line is a distinct
        # key in `custom` -- identical lines would collapse there and
        # hide the cost.
        run = Array.new(15) { |bit| i[bit] == 1 ? "\t" : " " }.join
        "%%BoundingBox:#{run}(atend)"
      end
      "%!PS-Adobe-3.0 EPSF-3.0\n#{lines.join("\n")}\n%%Title: Kept\n" \
        "%%EndComments\n%%Trailer\n%%BoundingBox: 0 0 100 50\n%%EOF\n"
    end

    def parsed_source(content)
      seen = []
      allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, arg|
        seen << arg
        original.call(arg)
      end
      handler.inspection(Claricle::Image.from_content(content, format: :eps))
      seen.first
    end

    # Four times the comments must not mean four times the input. An
    # equality, not a ceiling: a bound that still grew would satisfy
    # "smaller than the source" while leaving the cost quadratic.
    it "hands the delegate the same bytes whatever the repeat count" do
      small = parsed_source(atend_document(500))
      large = parsed_source(atend_document(2000))

      expect(large).to eq(small)
      # `%!`, the first box, the title and the sentinel -- nothing else.
      expect(large.count("\n")).to eq(4)
    end

    # Every whitelisted name is its own channel, so pinning the box
    # alone would leave five open. `%!` is a channel too: it is kept
    # unconditionally as the version line, and a header may repeat it.
    {
      "%%BoundingBox" => ->(i) { "%%BoundingBox: #{i} 0 100 50" },
      "%%HiResBoundingBox" => ->(i) { "%%HiResBoundingBox: not a box #{i}" },
      "%%Title" => ->(i) { "%%Title: t#{i}" },
      "%%Creator" => ->(i) { "%%Creator: c#{i}" },
      "%%CreationDate" => ->(i) { "%%CreationDate: d#{i}" },
      "%%LanguageLevel" => ->(i) { "%%LanguageLevel: n#{i}" },
      "%!" => ->(i) { "%!PS-Adobe-3.0 v#{i}" }
    }.each do |name, line|
      it "keeps only the first #{name} of 2,000" do
        repeated = Array.new(2000) { |i| line.call(i) }
        content = "%!PS-Adobe-3.0\n#{repeated.join("\n")}\n" \
                  "%%BoundingBox: 0 0 100 50\n%%EndComments\nshowpage\n"

        handed = parsed_source(content)

        expect(handed.scan(/^#{Regexp.escape(name)}/).size).to eq(1)
        expect(handed.count("\n")).to be <= 8
      end
    end
  end

  # The probe reads a bounded window first; a header running past it
  # must still be read in full rather than silently truncated -- DSC
  # sets no ceiling on a header's size, and the 629 KB header measured
  # for the quadratic-parse fix above is a real one.
  it "reads a header that spans more than one probe window" do
    Tempfile.create(["large_header", ".ps"]) do |file|
      file.write("%!PS-Adobe-3.0\n")
      2000.times { |i| file.write("%%For: person#{i}\n") }
      file.write("%%BoundingBox: 0 0 100 50\n%%Title: Kept\n%%EndComments\nshowpage\n")
      file.flush

      result = handler.inspection(Claricle::Image.from_path(file.path))

      expect(result).to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
      expect(result.meta).to include("title" => "Kept")
    end
  end

  # Every spec above this one measures the ANSWER, and the answer is the
  # same however many bytes were read to reach it -- so none of them
  # constrains the reading at all. Both of the two that were supposed to
  # still passed with the IO path replaced by an unbounded `raw.read`.
  # These count the bytes instead.
  describe "how much of a file the header costs" do
    # The reads that reach the file itself, in order. A path-born image
    # hands the open File to the handler, so wrapping `read` on that one
    # object records exactly what the handler asked the disk for.
    def recording(io, reads)
      allow(io).to receive(:read).and_wrap_original do |original, *args|
        original.call(*args).tap { |bytes| reads << bytes.to_s.bytesize }
      end
      io
    end

    def reads_for(path)
      reads = []
      opener = File.method(:open)
      allow(File).to receive(:open) do |name, *rest, &block|
        next opener.call(name, *rest, &block) unless name == path

        opener.call(name, *rest) { |io| block.call(recording(io, reads)) }
      end
      yield
      reads
    end

    # Exactly `size` bytes of ordinary, non-structural header lines ("%"
    # plus filler plus a line break), built to land a caller's own bytes
    # at a precise offset -- needed to put a straddling boundary exactly
    # where a spec wants it, which a repeated fixed-width line cannot
    # guarantee when `size` is not a multiple of that width.
    def exact_padding(size)
      count, rest = size.divmod(100)
      if [1, 2].include?(rest)
        count -= 1
        rest += 100
      end
      ("%#{"x" * 98}\n" * count) + (rest.zero? ? "" : "%#{"x" * (rest - 2)}\n")
    end

    def program(header_comments, body_lines)
      padding = "%%For: #{"x" * 60}\n" * header_comments
      body = "0 0 moveto showpage\n" * body_lines
      "%!PS-Adobe-3.0\n%%Title: Kept\n%%BoundingBox: 0 0 100 50\n" \
        "#{padding}%%EndComments\n#{body}"
    end

    # The probe already bounded THIS case, and the spec is kept so the
    # pair reads as one rule: a short header costs one probe.
    it "reads one probe of a large file whose header ends inside it" do
      Tempfile.create(["short_header", ".ps"]) do |file|
        file.binmode
        file.write(program(0, 40_000))
        file.flush
        # Built before the counting starts: detection opens the file too,
        # and its reads are not the handler's.
        image = Claricle::Image.from_path(file.path)

        reads = reads_for(file.path) do
          expect(handler.inspection(image))
            .to have_attributes(width: 100.0, parse_status: "ok")
        end

        expect(reads.sum).to eq(8192)
      end
    end

    it "stops at EndComments before a newline-free body" do
      Tempfile.create(["newline_free_body", ".ps"]) do |file|
        file.binmode
        file.write("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 50\n%%EndComments\n")
        file.write("%X#{"x" * 1_048_574}")
        file.flush
        image = Claricle::Image.from_path(file.path)

        reads = reads_for(file.path) do
          expect(handler.inspection(image))
            .to have_attributes(width: 100.0, height: 50.0, parse_status: "ok")
        end

        expect(reads).to eq([8192])
      end
    end

    it "classifies each line once in a multi-probe header" do
      comments = 2000
      padding = "%%For: #{"x" * 60}\n" * comments
      content = "%!PS-Adobe-3.0\n#{padding}" \
                "%%BoundingBox: 0 0 100 50\n%%Title: Kept\n%%EndComments\nshowpage\n"
      dsc = Claricle.const_get(:Handlers).const_get(:Dsc)
      checks = 0
      allow(dsc).to receive(:header_line?).and_wrap_original do |original, line|
        checks += 1
        original.call(line)
      end

      Tempfile.create(["linear_header", ".ps"]) do |file|
        file.binmode
        file.write(content)
        file.flush

        result = handler.inspection(Claricle::Image.from_path(file.path))

        expect(result).to have_attributes(width: 100.0, height: 50.0,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Kept")
      end

      expect(checks).to be <= comments + 2
    end

    # And this is the case the probe did NOT bound. One byte of header
    # past the first window and the unbounded `read` behind it
    # materialised the whole remainder -- instrumented on a 16 MB
    # program with a 10 KB header, the reads were 8,192 and then
    # 16,779,169. The cost has to follow the HEADER, not the file.
    it "reads no more than the header when the file dwarfs it" do
      Tempfile.create(["long_header", ".ps"]) do |file|
        file.binmode
        content = program(160, 40_000)
        file.write(content)
        file.flush
        header_bytes = content.index("%%EndComments") + "%%EndComments\n".bytesize
        image = Claricle::Image.from_path(file.path)

        reads = reads_for(file.path) do
          expect(handler.inspection(image))
            .to have_attributes(width: 100.0, parse_status: "ok")
        end

        # The case really is the long-header path, and the file really
        # does dwarf the header.
        expect(header_bytes).to be > 8192
        expect(content.bytesize).to be > header_bytes * 50
        # Header plus at most the one probe that straddles the boundary.
        expect(reads.sum).to be <= header_bytes + 8192
        expect(reads.sum).to be < content.bytesize / 10
      end
    end

    # Reading a probe at a time means a probe boundary can land ANYWHERE
    # in a line, and one landing exactly one byte in leaves a lone `%` as
    # the chunk's last line. A lone `%` is a DSC terminator, not a header
    # comment, so the scan reports the header ending one byte short of
    # the chunk -- which reads as a boundary safely inside it.
    #
    # The arithmetic is exact, not lucky: the 55-byte preamble plus
    # 68-byte comments puts probe six (49,152) one byte into a line, so
    # this fixture reproduces it every run. Measured before the fix: a
    # 2,720,069-byte header published as 49,151 bytes, with the title and
    # the sentinel behind it simply gone.
    #
    # Trusting the bytes up to the last line TERMINATOR instead of the
    # whole chunk is what closes it -- an AMBIGUOUS partial tail, one
    # `scan_partial_line` cannot yet classify either way, can never decide
    # where the header ends on its own. A DECISIVE partial tail is a
    # different case: see "does not report truncated when the header
    # already ended before a newline-free body" below, where a pending
    # body line's prefix alone is enough to end the header early.
    it "does not end the header on a line a probe boundary split" do
      # 15 + 14 + 26 = a 55-byte preamble, then 68-byte comments, which
      # puts probe six exactly one byte into a line.
      preamble = "%!PS-Adobe-3.0\n%%Title: Kept\n%%For: #{"a" * 18}\n"
      content = "#{preamble}#{"%%For: #{"x" * 60}\n" * 2000}" \
                "%%BoundingBox: 0 0 100 50\n%%EndComments\nshowpage\n"
      expect(preamble.bytesize).to eq(55)
      expect(content.byteslice(49_151, 1)).to eq("%")

      Tempfile.create(["split_boundary", ".ps"]) do |file|
        file.binmode
        file.write(content)
        file.flush

        result = handler.inspection(Claricle::Image.from_path(file.path))

        # The box sits BEHIND the split boundary on purpose. A header cut
        # short there keeps the title and loses the box, so the box is
        # the only thing that proves the whole header was read.
        expect(result).to have_attributes(width: 100.0, height: 50.0,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Kept")
      end
    end

    # The shape none of the above cases produce: no %%EndComments, and
    # every line satisfies Dsc.header_line? (an ordinary comment), so
    # neither of HeaderScanner#classify's two exits ever fires. Before the
    # scan limit existed this read to EOF -- reproduced independently on
    # this branch at 1-10 MB (0.07s-2.48s, already super-linear) and
    # reported at 10-100 MB (1.9s-144s, 4.64 GB peak RSS) in the brief that
    # started this work.
    #
    # Stubbed to a small limit so the spec stays fast and deterministic
    # rather than needing a multi-MB fixture to prove the bound binds. The
    # limit is an exact multiple of HEADER_PROBE_BYTES (as the real 8 MiB
    # limit also is: 8*1024*1024 / 8192 == 1024), so the read loop detects
    # exhaustion on the very chunk that reaches the limit and asks for no
    # probe beyond it.
    it "stops well short of a header that never ends, and reports failed" do
      Tempfile.create(["never_ending", ".ps"]) do |file|
        file.binmode
        # 20,000 lines * 50 bytes = ~1 MB, several times the stubbed limit
        # below, and %%EndComments never appears.
        file.write("%!PS-Adobe-3.0\n#{"%comment #{"x" * 40}\n" * 20_000}")
        file.flush
        image = Claricle::Image.from_path(file.path)
        stub_const("Claricle::Handlers::Postscript::HEADER_LIMIT_BYTES", 3 * 8192)

        result = nil
        reads = reads_for(file.path) { result = handler.inspection(image) }

        expect(result.parse_status).to eq("failed")
        expect(result.issues.map(&:code)).to eq(["postscript.header_unreadable"])
        expect(reads.sum).to eq(3 * 8192)
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Postscript)
              .send(:private_constant, :HEADER_LIMIT_BYTES)
    end

    # What truncating mid-document actually risks: `Dsc.settled?` (and the
    # `disputed?`/`continued?` checks it composes) can only see the bytes
    # in front of it. A `%%+` continuation landing one byte past the
    # limit is invisible to a truncated read, so a naive "publish what was
    # read" answer would report the fragment as a complete, undisputed
    # title -- when the full document marks it continued and suppresses
    # it. Measured against this exact shape before this guard existed: it
    # reported `title: "First part"`.
    it "does not publish a title whose continuation falls past the limit" do
      Tempfile.create(["straddled_continuation", ".ps"]) do |file|
        file.binmode
        limit = 3 * 8192
        preamble = "%!PS-Adobe-3.0\n"
        title_line = "%%Title: First part\n"
        # Padding sized so title_line ends exactly 5 bytes before the
        # limit, leaving "%%+ m" -- an incomplete line -- as the pending
        # bytes at the cut.
        padding = exact_padding(limit - preamble.bytesize - title_line.bytesize - 5)
        file.write("#{preamble}#{padding}#{title_line}%%+ more\n%%EndComments\nshowpage\n")
        file.flush
        image = Claricle::Image.from_path(file.path)
        stub_const("Claricle::Handlers::Postscript::HEADER_LIMIT_BYTES", limit)

        result = handler.inspection(image)

        expect(result.parse_status).to eq("failed")
        expect(result.meta).to be_nil
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Postscript)
              .send(:private_constant, :HEADER_LIMIT_BYTES)
    end

    # The same mechanism on a box rather than a scalar field: a conflicting
    # %%BoundingBox declared past the limit is invisible to a truncated
    # read, so `Dsc.disputed?` sees only the first declaration and cannot
    # refuse it -- a naive "publish what was read" answer would report a
    # box the full document explicitly disputes.
    it "does not publish a bounding box whose conflicting repeat falls past the limit" do
      Tempfile.create(["straddled_dispute", ".ps"]) do |file|
        file.binmode
        limit = 3 * 8192
        preamble = "%!PS-Adobe-3.0\n"
        box_line = "%%BoundingBox: 0 0 100 50\n"
        # Padding alone spans the whole limit, so the conflicting second
        # declaration below is guaranteed to fall entirely past the cut --
        # the truncated read never sees it.
        padding = exact_padding(limit)
        file.write("#{preamble}#{box_line}#{padding}%%BoundingBox: 0 0 200 200\n%%EndComments\nshowpage\n")
        file.flush
        image = Claricle::Image.from_path(file.path)
        stub_const("Claricle::Handlers::Postscript::HEADER_LIMIT_BYTES", limit)

        result = handler.inspection(image)

        expect(result.parse_status).to eq("failed")
        expect(result.meta).to be_nil
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Postscript)
              .send(:private_constant, :HEADER_LIMIT_BYTES)
    end

    # The false positive the ordering inside #scan existed to prevent: a
    # header that has ALREADY correctly ended -- a disqualifying body line
    # that plainly is not a comment -- must not be reported as truncated
    # just because that body line has no terminator yet and pushes the
    # byte count over the limit while still pending. The header content
    # here ends well under the limit; only the trailing, newline-free
    # "showpage" body crosses it.
    it "does not report truncated when the header already ended before a newline-free body" do
      Tempfile.create(["ended_before_body", ".ps"]) do |file|
        file.binmode
        limit = 3 * 8192
        preamble = "%!PS-Adobe-3.0\n"
        header_content = preamble + exact_padding(limit - 7000 - preamble.bytesize)
        file.write("#{header_content}showpage #{" " * 30_000}")
        file.flush
        image = Claricle::Image.from_path(file.path)
        stub_const("Claricle::Handlers::Postscript::HEADER_LIMIT_BYTES", limit)

        result = handler.inspection(image)

        expect(result.parse_status).to eq("ok")
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Postscript)
              .send(:private_constant, :HEADER_LIMIT_BYTES)
    end

    # The same false-positive family, from the sentinel side rather than a
    # disqualifying line: a lone trailing CR at the very end of a probe is
    # deliberately left unclassified (`pending_cr?`/`wait_on_cr`), so a
    # CRLF split across two reads is not misread as a CR-terminated line
    # followed by a bogus empty LF-only line. `%%EndComments\r` landing
    # exactly at the ceiling is decisively the sentinel whichever way that
    # CR resolves, and must not be truncated while still waiting to find
    # out.
    it "does not report truncated when a CR-terminated sentinel lands exactly at the limit" do
      Tempfile.create(["cr_sentinel_at_limit", ".ps"]) do |file|
        file.binmode
        limit = 3 * 8192
        preamble = "%!PS-Adobe-3.0\n"
        sentinel = "%%EndComments\r"
        padding = exact_padding(limit - preamble.bytesize - sentinel.bytesize)
        file.write("#{preamble}#{padding}#{sentinel}showpage title here\n")
        file.flush
        image = Claricle::Image.from_path(file.path)
        stub_const("Claricle::Handlers::Postscript::HEADER_LIMIT_BYTES", limit)

        result = handler.inspection(image)

        expect(result.parse_status).to eq("ok")
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Postscript)
              .send(:private_constant, :HEADER_LIMIT_BYTES)
    end

    # What the CR grace above must NOT do: renew itself indefinitely. A
    # source built so every single probe boundary lands on a CR -- an
    # ordinary comment line sized to divide HEADER_PROBE_BYTES evenly --
    # re-armed the exemption on every append before `@cr_grace_used`
    # existed, so a source many times the limit read to completion with
    # the scan never truncating at all. This is the never-ending-header
    # hang this whole change exists to close, reopened through the CR
    # exemption alone.
    it "still truncates when every probe boundary lands on a pending CR" do
      Tempfile.create(["repeated_cr_boundary", ".ps"]) do |file|
        file.binmode
        limit = 3 * 8192
        line = "%#{"x" * 62}\r" # 64 bytes, divides 8192 evenly
        lines_per_probe = 8192 / line.bytesize
        preamble = "%!PS-Adobe-3.0\n"
        first_probe = preamble + "%#{"x" * (64 - preamble.bytesize - 2)}\r" +
                      (line * (lines_per_probe - 1))
        # 10 probes' worth, far more than the 3-probe limit, and
        # %%EndComments never appears.
        file.write(first_probe + (line * lines_per_probe * 9))
        file.flush
        image = Claricle::Image.from_path(file.path)
        stub_const("Claricle::Handlers::Postscript::HEADER_LIMIT_BYTES", limit)

        result = nil
        reads = reads_for(file.path) { result = handler.inspection(image) }

        expect(result.parse_status).to eq("failed")
        # The limit, plus at most one probe of CR grace, plus at most one
        # probe for the partial-line check -- never the full ten probes.
        expect(reads.sum).to be <= limit + (2 * 8192)
        expect(reads.sum).to be < file.size / 2
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Postscript)
              .send(:private_constant, :HEADER_LIMIT_BYTES)
    end

    # A header that ends well inside the bound must be unaffected by it --
    # this holds for the many short-header examples elsewhere in this
    # file, all of which run against the real 8 MiB HEADER_LIMIT_BYTES and
    # would fail here if the bound disturbed a normal, short header. A
    # dedicated example asserting only that would pass identically whether
    # the bound exists or not (a header this small parses the same either
    # way), so it cannot prove anything a mutation of the fix would catch
    # -- see mutation-check.sh's verdict on this diff.
  end

  # Nothing guarantees the tag on a String of raw bytes, and these bytes
  # are a perfectly good EPS whatever it says. The delegate disagrees --
  # it raises Encoding::CompatibilityError out of String#strip on the
  # UTF-16 tags -- so the handler hands it a binary view. ASCII-8BIT,
  # UTF-8 and ISO-8859-1 all pass without that fix, which is exactly why
  # a single-encoding example misses it.
  describe "encoding tags on the same bytes" do
    %w[ASCII-8BIT UTF-8 UTF-16LE UTF-16BE ISO-8859-1].each do |encoding|
      it "reads an EPS tagged #{encoding}" do
        bytes = File.binread(fixture("basic.eps")).dup.force_encoding(encoding)
        image = Claricle::Image.from_content(bytes, format: :eps)

        result = handler.inspection(image)

        expect(result).to have_attributes(width: 100.0, height: 50.0,
                                          parse_status: "ok")
        expect(result.meta).to include("title" => "Baseline figure")
      end
    end

    # Image ownership is unconditional, even when the caller's String is
    # already frozen and binary. The header the delegate sees is a slice
    # of the equal, independently owned bytes.
    it "uses equal frozen binary content in a distinct owned object" do
      bytes = File.binread(fixture("basic.eps")).freeze
      image = Claricle::Image.from_content(bytes, format: :eps)
      seen = []

      allow(Eikogram::Postscript).to receive(:parse).and_wrap_original do |original, arg|
        seen << arg
        original.call(arg)
      end
      handler.inspection(image)

      expect(image.content).to eq(bytes)
      expect(image.content).not_to equal(bytes)
      expect(seen.first).to eq(bytes[0, bytes.index("%%EndComments") + 14])
    end
  end

  # The six edges item 04 wires from this handler: eps -> svg/emf/ps and
  # ps -> svg/emf/eps, through vectory (Eikogram::Svg::Eps / Eikogram::Svg::Ps). One
  # class owns both source formats, unlike svg.rb/metafile.rb where the
  # handler's own format and its delegate class are both singular -- so
  # every marker and refusal below is checked per SOURCE format, not just
  # per target. Mirrors svg_spec.rb's own "#convert" block shape.
  describe "#convert" do
    def convert_fixture(name)
      File.join(__dir__, "..", "..", "fixtures", "convert", name)
    end

    def convert_image(name)
      Claricle::Image.from_path(convert_fixture(name))
    end

    # Measured against the real, committed fixture bytes -- without these,
    # swapping CONVERT_TARGET_METHODS leaves every example in a bare loop
    # green. Does NOT catch a DELEGATE_CLASS_NAMES swap for the svg/emf
    # targets: Eikogram::Svg::Eps and Eikogram::Svg::Ps produce byte-identical
    # to_svg/to_emf output for this fixture, so only the eps<->ps edges
    # would go red under that mutant, and only because same-format
    # conversion is refused, not because the marker caught the swap.
    # eps -> emf and ps -> emf share one marker on purpose: vectory's Emf
    # writer does not vary its header by source format.
    def content_marker_for(target)
      {
        svg: "<svg xmlns=\"http://www.w3.org/2000/svg\" ",
        emf: "\x01\x00\x00\x00X\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00d\x00\x00\x00" \
             "2\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00U\n\x00\x00*\x05\x00\x00 EMF",
        eps: "%!PS-Adobe-3.0 EPSF-3.0\n%%Creator: Eikogram::Postscript",
        ps: "%!PS-Adobe-3.0\n%%Creator: Eikogram::Postscript 0.2.2\n"
      }.fetch(target)
    end

    {
      eps: %i[svg emf ps],
      ps: %i[svg emf eps]
    }.each do |source, targets|
      targets.each do |target|
        it "converts rect_and_line.#{source} to #{target}, matching the real delegate output" do
          conversion = handler.convert(convert_image("rect_and_line.#{source}"), to: target)

          expect(conversion.content).to start_with(content_marker_for(target))
          expect(conversion.target_format).to eq(target.to_s)
          expect(conversion.source_format).to eq(source.to_s)
        end

        # Lossiness.classify (lossiness.rb) returns early unless
        # source_format == :svg, so every edge from THIS handler is
        # "unknown" whatever the target -- unlike svg.rb, where the
        # classification is real. Pinned per edge, not asserted once,
        # the same shape svg_spec.rb pins its own lossy cases in.
        it "classifies rect_and_line.#{source} -> #{target} as unknown, never a real claim from a non-svg source" do
          conversion = handler.convert(convert_image("rect_and_line.#{source}"), to: target)

          expect(conversion.lossiness).to eq("unknown")
        end
      end

      # convert_to declares the union both :eps and :ps can reach (the
      # class-level declaration cannot vary per image), so a same-format
      # request passes that check and must be refused here explicitly --
      # this is the one case #convert (postscript.rb) guards beyond what
      # `self.class.convert_targets.include?(to)` alone catches. Proven by
      # construction: weakening `run`'s combined guard back to
      # `convert_targets.include?(to)` alone left this example calling
      # `DELEGATE_CLASS_NAMES.fetch(:#{source}).from_content(...).public_send(:to_#{source})`,
      # and neither Eikogram::Svg::Eps nor Eikogram::Svg::Ps defines that method, so it
      # raised a leaked `ConversionError: NoMethodError` instead of
      # `UnsupportedFormat`.
      it "refuses to convert #{source} to itself" do
        expect { handler.convert(convert_image("rect_and_line.#{source}"), to: source) }
          .to raise_error(Claricle::UnsupportedFormat, /:#{source} is not supported for convert to :#{source}/)
      end
    end

    it "refuses a target no format reaches (:png)" do
      expect { handler.convert(convert_image("rect_and_line.eps"), to: :png) }
        .to raise_error(Claricle::UnsupportedFormat, /:eps is not supported for convert to :png/)
    end

    it "converts a content-born image, with source_path nil" do
      content = File.binread(convert_fixture("rect_and_line.eps"))
      image = Claricle::Image.from_content(content, format: :eps)

      conversion = handler.convert(image, to: :svg)

      expect(conversion.source_path).to be_nil
    end

    it "carries the source path through for a path-born image" do
      conversion = handler.convert(convert_image("rect_and_line.eps"), to: :svg)

      expect(conversion.source_path).to eq(convert_fixture("rect_and_line.eps"))
    end

    it "leaves output_path nil, for the caller to fill in once written" do
      conversion = handler.convert(convert_image("rect_and_line.eps"), to: :svg)

      expect(conversion.output_path).to be_nil
    end

    # Two independently reproducible delegate failures (measured directly
    # against Eikogram::Svg::Eps/Eikogram::Svg::Ps, not guessed), through the real
    # chain -- Eikogram::Postscript::LexError on an unterminated string literal and
    # Eikogram::Postscript::SyntaxError on unbalanced procedure braces. Neither is a
    # defect in postscript.rb: this method's body calls nothing but the
    # delegate chain, mirroring svg.rb's/metafile.rb's own documented
    # `rescue StandardError` deviation from the house explicit-class
    # convention (both cited in convert_content's own comment above).
    {
      "an unterminated string literal" => "(unterminated string",
      "unbalanced procedure braces" => "{" * 100
    }.each do |description, bad_content|
      %i[eps ps].each do |source|
        it "wraps a delegate parse failure (#{description}) as ConversionError (source: #{source})" do
          image = Claricle::Image.from_content(bad_content, format: source)

          expect { handler.convert(image, to: :svg) }
            .to raise_error(Claricle::ConversionError, /Eikogram::Postscript::(Lex|Syntax)Error/)
        end
      end
    end

    # Mirrors svg.rb's own two byte-limit stub tests verbatim in shape,
    # substituting the PostscriptConvert module/constant name (the convert
    # path lives there, not on Postscript itself -- see PostscriptConvert's
    # own comment for why) and content-born format -- stub_const keeps this
    # fast, crossing the real 200MiB limit needs no real 200MiB file, only
    # a limit small enough for an ordinary string to exceed it.
    it "refuses content over the convert byte limit before reaching the delegate" do
      stub_const("Claricle::Handlers::PostscriptConvert::MAX_CONVERT_BYTES", 10)
      oversized = Claricle::Image.from_content("x" * 11, format: :eps)

      expect { handler.convert(oversized, to: :svg) }
        .to raise_error(Claricle::ConversionError, /exceeds the 10-byte convert limit/)
    ensure
      Claricle.const_get(:Handlers).const_get(:PostscriptConvert).send(:private_constant, :MAX_CONVERT_BYTES)
    end

    # The cap has to bound the READ, not just the delegate call -- a
    # content-born image is already fully in memory before #convert ever
    # runs, so only a path-backed image can prove the fix, the same
    # distinction svg.rb's own pair of tests draws.
    it "refuses a path-backed file over the convert byte limit without reading it whole" do
      stub_const("Claricle::Handlers::PostscriptConvert::MAX_CONVERT_BYTES", 10)
      Tempfile.create(["oversized", ".eps"]) do |file|
        file.binmode
        file.write("x" * 11)
        file.flush
        image = Claricle::Image.new(format: :eps, path: file.path)

        expect { handler.convert(image, to: :svg) }
          .to raise_error(Claricle::ConversionError, /10-byte convert limit/)
        expect(image.instance_variable_get(:@content)).to be_nil
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:PostscriptConvert).send(:private_constant, :MAX_CONVERT_BYTES)
    end

    # A DOS/Windows binary-preview EPS (detector_spec.rb's own `binary_eps`
    # shape): signature, then the declared [offset, length] fields, then a
    # binary preview, then the PostScript section, then trailing bytes the
    # wrapper never declares.
    def wrap_binary_eps(postscript, preview: "(unterminated".b, trailing: "{bad trailing".b)
      offset = 30 + preview.bytesize
      "\xC5\xD0\xD3\xC6".b +
        [offset, postscript.bytesize, 30, preview.bytesize, 0, 0].pack("V6") +
        [0xFFFF].pack("v") + preview + postscript + trailing
    end

    it "converts only the declared postscript section of a DOS-EPS wrapper, ignoring the preview and trailing bytes" do
      plain = File.binread(convert_fixture("rect_and_line.eps"))
      wrapped = wrap_binary_eps(plain)
      image = Claricle::Image.from_content(wrapped, format: :eps)

      wrapped_conversion = handler.convert(image, to: :svg)
      plain_conversion = handler.convert(convert_image("rect_and_line.eps"), to: :svg)

      # The preview text ("(unterminated) is unbalanced PostScript syntax and
      # the trailing bytes are not PostScript at all -- either one reaching
      # the delegate raises or changes the SVG, so byte-identical output to
      # the plain (unwrapped) conversion is the proof the range, not the
      # whole container, was what got converted.
      expect(wrapped_conversion.content).to eq(plain_conversion.content)
    end

    it "refuses a DOS-EPS wrapper whose declared postscript range runs past the end of the file" do
      plain = File.binread(convert_fixture("rect_and_line.eps"))
      wrapped = wrap_binary_eps(plain, trailing: "".b)
      # Cuts into the declared postscript section itself, not just the
      # (already absent) trailing bytes -- the header still declares the
      # ORIGINAL length, which is now longer than what is actually left.
      truncated = wrapped.byteslice(0, wrapped.bytesize - 1)
      image = Claricle::Image.from_content(truncated, format: :eps)

      expect { handler.convert(image, to: :svg) }
        .to raise_error(Claricle::ConversionError, /declares a postscript range outside the file/)
    end
  end
end
