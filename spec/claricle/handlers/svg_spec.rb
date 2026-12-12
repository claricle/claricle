# frozen_string_literal: true

require "English"
require "open3"
# The DOM parser. `inspection` never loads it -- it reads a bounded root
# prefix -- but `conformance_report` does (svg.rb requires rexml/document
# for its well-formedness gate), so "the library never loads it" stopped
# being true when conform arrived.
require "rexml/document"
require "rexml/security"
# FileUtils for the XXE example, which keeps its canary file alive across
# the whole example rather than letting a block form delete it early.
require "fileutils"
require "tempfile"
require "stringio"
require_relative "../../support/svg_conform_results"

RSpec.describe "Claricle SVG handler" do
  let(:handler) { Claricle.const_get(:Handlers).const_get(:Svg).new }
  let(:svg_ns) { "http://www.w3.org/2000/svg" }

  let(:with_svg_file) do
    lambda do |source, &block|
      Tempfile.create(["svg", ".svg"]) do |file|
        file.binmode
        file.write(source)
        file.flush
        block.call(file.path)
      end
    end
  end

  def svg(attributes, body = "")
    %(<svg xmlns="#{svg_ns}" #{attributes}>#{body}</svg>)
  end

  def inspect_svg(source)
    handler.inspection(Claricle::Image.from_content(source, format: :svg))
  end

  def canonical_prefix
    boundaries = [
      0xC0, 0xD6, 0xD8, 0xF6, 0xF8, 0x2FF, 0x370, 0x37D,
      0x37F, 0x1FFF, 0x200C, 0x200D, 0x2070, 0x218F, 0x2C00, 0x2FEF,
      0x3001, 0xD7FF, 0xF900, 0xFDCF, 0xFDF0, 0xFFFD, 0x10000, 0xEFFFF
    ]
    "a#{boundaries.pack("U*")}-.0\u{B7}\u{300}\u{36F}\u{203F}\u{2040}"
  end

  # `read` is the only call the reader is allowed to make, so it is the
  # only one counted in bytes. Everything else is counted as an event
  # that must never happen -- and the list is INVERTED for that: naming
  # the readers to watch was tried and lost three times, to readpartial,
  # to `pos = 0` and to pread. So every method a File has is watched,
  # minus the handful the plumbing itself needs.
  def allowed_calls
    %i[read close closed? path to_path to_io fileno]
  end

  # Subtracting Object's methods is what makes the list manageable, and
  # it is also a hole: copying the file is how you get an unwatched
  # handle on it, and `dup` and `clone` both come from Object, so the
  # subtraction removed them. A mutant duped the file and read the whole
  # body through the copy -- neither the copy nor its reads were ever
  # seen. They go back in by name.
  def watched_calls
    (File.instance_methods - Object.instance_methods - allowed_calls) | %i[dup clone]
  end

  def read_recorder(taken)
    recorder = Module.new
    recorder.define_method(:read) do |*args, **kwargs, &block|
      super(*args, **kwargs, &block).tap { |bytes| taken[:read] += bytes.to_s.bytesize }
    end
    count_calls(recorder, taken, watched_calls)
    recorder
  end

  def count_calls(recorder, taken, names)
    names.each do |name|
      recorder.define_method(name) do |*args, **kwargs, &block|
        super(*args, **kwargs, &block).tap { taken[:other] += 1 }
      end
    end
  end

  # Installs the recorder on every file opened from here on. Whatever
  # has already been opened is untouched, which is what keeps
  # detection's own reads out of the count.
  def watch_reads(taken)
    recorder = read_recorder(taken)
    allow(File).to receive(:open).and_wrap_original do |open, *args, &block|
      next open.call(*args, &block) unless block

      open.call(*args) do |file|
        file.singleton_class.prepend(recorder)
        block.call(file)
      end
    end
  end

  describe "dimensions" do
    it "reads a plain number as user units" do
      expect(inspect_svg(svg(%(width="100" height="50"))))
        .to have_attributes(width: 100.0, height: 50.0)
    end

    # vectory rounds this to 11; reading the attribute keeps it.
    it "keeps decimal precision" do
      expect(inspect_svg(svg(%(width="10.5" height="20.25"))).width).to eq(10.5)
    end

    # Computed from 1in = 96px, not copied. 72pt, 6pc and 1in are all 96.
    {
      "px" => 1.0, "in" => 96.0, "pc" => 16.0, "pt" => 96.0 / 72,
      "cm" => 96.0 / 2.54, "mm" => 96.0 / 25.4, "Q" => 96.0 / 101.6
    }.each do |unit, factor|
      it "converts #{unit} to CSS px" do
        expect(inspect_svg(svg(%(width="1#{unit}"))).width).to be_within(1e-9).of(factor)
      end
    end

    it "agrees with the identities the table rests on" do
      %w[72pt 6pc 1in].each do |declared|
        expect(inspect_svg(svg(%(width="#{declared}"))).width).to be_within(1e-9).of(96.0)
      end
    end

    # A relative unit has no absolute value without a viewport or font
    # metrics, so the numeric prefix would be a fiction.
    %w[% em ex rem ch vw vh vmin vmax].each do |unit|
      it "leaves a #{unit} dimension nil" do
        expect(inspect_svg(svg(%(width="100#{unit}"))).width).to be_nil
      end
    end

    # SVG 1.1 5.1.2: "A negative value is an error ... A value of zero
    # disables rendering of the element." The spec draws the line at the
    # sign, not at zero -- a negative width/height is unusable the same
    # way an unparseable or relative one is, and zero is a real,
    # degenerate measurement, not an error.
    it "leaves a negative width nil" do
      expect(inspect_svg(svg(%(width="-10")))).to have_attributes(width: nil)
    end

    it "leaves a negative height nil" do
      expect(inspect_svg(svg(%(height="-10")))).to have_attributes(height: nil)
    end

    # Every other negative example here has magnitude >= 2, so on its own
    # this table cannot tell "any negative value is unusable" apart from
    # "a value negative enough is unusable" -- a magnitude-threshold guard
    # coarser than 0.0001 would pass all of them. This example only
    # narrows that gap; no finite set of examples closes it to zero,
    # since an arbitrarily smaller magnitude always evades a strict
    # threshold. The shipped guard (`value&.negative?`) has no threshold
    # -- it is an exact IEEE sign check -- so the code itself is not
    # exposed to this gap, only a suite relying on this example alone
    # would be.
    it "leaves a barely negative width nil" do
      expect(inspect_svg(svg(%(width="-0.0001")))).to have_attributes(width: nil)
    end

    # Every ABSOLUTE_UNITS factor is a positive constant (svg.rb:43-51), so
    # unit conversion cannot flip a value's sign -- checking before or after
    # conversion is mathematically indistinguishable through this handler,
    # and no example can prove the guard runs on one side rather than the
    # other. This one only pins that a negative value survives conversion
    # and is still rejected, which conversion alone does not guarantee (a
    # bug that dropped the guard after introducing `scale` would pass the
    # bare-number examples above and fail only here).
    it "leaves a negative width nil after unit conversion" do
      expect(inspect_svg(svg(%(width="-10cm")))).to have_attributes(width: nil)
    end

    it "keeps a plain zero as a real measurement" do
      expect(inspect_svg(svg(%(width="0")))).to have_attributes(width: 0.0)
    end

    # -0.0 == 0.0 in IEEE 754, so a declared "-0" does not trip the
    # negative guard above -- it stays a real measurement, not nil. The
    # matcher below only proves that (eq treats -0.0 and 0.0 as equal);
    # it does not assert which of the two signs comes back, because the
    # contract never promised one.
    it "keeps a declared negative zero as a real measurement, not nil" do
      expect(inspect_svg(svg(%(width="-0")))).to have_attributes(width: 0.0)
    end

    it "keeps the declaration in meta whatever the unit" do
      inspection = inspect_svg(svg(%(width="100%" height="10mm")))

      expect(inspection.meta).to include("width" => "100%", "height" => "10mm")
    end

    # A viewBox defines an aspect ratio, not an intrinsic size (D15).
    # vectory answers 100x50 here.
    it "does not take dimensions from the viewBox" do
      inspection = inspect_svg(svg(%(viewBox="0 0 100 50")))

      expect(inspection).to have_attributes(width: nil, height: nil)
      expect(inspection.meta).to include("viewBox" => "0 0 100 50")
    end

    it "reports a width with no height" do
      expect(inspect_svg(svg(%(width="7"))))
        .to have_attributes(width: 7.0, height: nil)
    end

    it "reports a height with no width" do
      expect(inspect_svg(svg(%(height="7"))))
        .to have_attributes(width: nil, height: 7.0)
    end

    it "leaves both nil for a dimensionless SVG" do
      expect(inspect_svg(svg("")))
        .to have_attributes(width: nil, height: nil, parse_status: "ok")
    end

    # These fail at three different points, which is why all four are
    # here. `auto` and `abc` never reach Float() at all -- the number
    # grammar rejects them. `1e9999` parses, to Infinity. `1e308` parses
    # to a finite Float and only overflows once it is multiplied by 96.
    {
      "auto" => "auto", "an unknown token" => "abc",
      "an overflowing literal" => "1e9999",
      "a value that overflows only after conversion" => "1e308in"
    }.each do |label, declared|
      it "leaves the dimension nil for #{label}" do
        expect(inspect_svg(svg(%(width="#{declared}"))).width).to be_nil
      end
    end

    # The overflow reaches to_json as "Infinity not allowed in JSON",
    # so this is the difference between exit 0 and exit 4.
    it "serializes an overflowing dimension without raising" do
      expect { inspect_svg(svg(%(width="1e308in"))).to_json }.not_to raise_error
    end
  end

  describe "whitespace around a dimension" do
    # XML attribute-value normalization keeps surrounding whitespace for
    # a CDATA attribute, so these arrive with it and it is not part of
    # the value the document means.
    { "a leading space" => " 100", "a trailing space" => "100 ",
      "a tab" => "&#x9;100", "a newline" => "&#xA;100",
      "a carriage return" => "&#xD;100" }.each do |label, declared|
      it "ignores #{label}" do
        expect(inspect_svg(svg(%(width="#{declared}"))).width).to eq(100.0)
      end
    end

    # `\s` would accept these; XML's whitespace set does not, so they
    # are not whitespace and the value is not a dimension.
    #
    # XML 1.0 goes further and forbids the characters altogether, so a
    # complete parse rejects the document -- measured, REXML's DOM
    # raises on both. Inspection does not judge that: its scope is the
    # root prefix, and the dimension is nil either way.
    { "a vertical tab" => "&#xB;100", "a form feed" => "&#xC;100" }.each do |label, declared|
      it "does not treat #{label} as whitespace" do
        expect(inspect_svg(svg(%(width="#{declared}"))).width).to be_nil
      end
    end
  end

  # XML 1.0 3.3.3. Both halves are pinned, because normalizing
  # everything erases the difference just as surely as normalizing
  # nothing, and the two would then report the same metadata for two
  # documents that say different things.
  describe "attribute-value normalization" do
    { "a literal newline" => "a\nb", "a literal tab" => "a\tb",
      "a literal carriage return" => "a\rb",
      # One line ending, so ONE space: XML's line-end rule runs first.
      "a literal CRLF" => "a\r\nb" }.each do |label, declared|
      it "replaces #{label} with a space" do
        expect(inspect_svg(svg(%(id="#{declared}"))).meta["id"]).to eq("a b")
      end
    end

    { "a newline" => ["&#xA;", "\n"], "a tab" => ["&#x9;", "\t"],
      "a carriage return" => ["&#xD;", "\r"] }.each do |label, (reference, kept)|
      it "keeps #{label} written as a reference" do
        expect(inspect_svg(svg(%(id="a#{reference}b"))).meta["id"]).to eq("a#{kept}b")
      end
    end
  end

  describe "the complete inspection" do
    it "is pinned exactly for a readable root" do
      inspection = inspect_svg(svg(%(width="100" height="50" viewBox="0 0 100 50")))

      expect(inspection).to have_attributes(
        format: "svg", width: 100.0, height: 50.0, dpi: nil, color_space: nil,
        parse_status: "ok"
      )
      expect(inspection.issues).to be_empty
      expect(inspection.meta).to eq(
        "xmlns" => "http://www.w3.org/2000/svg",
        "width" => "100", "height" => "50", "viewBox" => "0 0 100 50"
      )
    end

    # Readable and unreadable are separate constructors, so the failed
    # branch could otherwise omit format or leak metadata.
    {
      "a malformed root tag" => %(<svg xmlns="x" width=),
      "no root element at all" => "",
      "an unusable encoding name" => %(<?xml version="1.0" encoding="not-a-charset"?><svg/>)
    }.each do |label, source|
      it "is pinned exactly for #{label}" do
        inspection = inspect_svg(source)

        expect(inspection).to have_attributes(
          format: "svg", width: nil, height: nil, dpi: nil,
          color_space: nil, parse_status: "failed"
        )
        expect(inspection.meta).to be_nil
        expect(inspection.issues.map { |i| [i.severity, i.code, i.message] })
          .to eq([["error", "svg.root_unreadable", "SVG root element could not be read"]])
      end
    end
  end

  describe "qualified root names" do
    it "inspects the canonical XML QName grammar through an ordinary prolog" do
      prefix = canonical_prefix
      source = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <?#{prefix} probe?>
        <!DOCTYPE #{prefix}:svg>
        <#{prefix}:svg xmlns:#{prefix}="#{svg_ns}" width="7"/>
      XML

      expect(inspect_svg(source))
        .to have_attributes(parse_status: "ok", width: 7.0,
                            meta: include("xmlns:#{prefix}" => svg_ns))
    end

    it "inspects a canonical prefix defaulted by an internal DTD" do
      prefix = canonical_prefix
      source = <<~XML
        <!DOCTYPE #{prefix}:svg [
          <!ATTLIST #{prefix}:svg xmlns:#{prefix} CDATA "#{svg_ns}"
            width CDATA "7" kind (#{prefix}|plain) "#{prefix}">
        ]>
        <#{prefix}:svg/>
      XML

      expect(inspect_svg(source))
        .to have_attributes(parse_status: "ok", width: 7.0,
                            meta: include("xmlns:#{prefix}" => svg_ns, "kind" => prefix))
    end

    it "inspects declaration-less UTF-8 QNames from content and a path" do
      source = %(<é:svg xmlns:é="#{svg_ns}" width="7"/>)
      inspections = [inspect_svg(source)]
      with_svg_file.call(source) do |path|
        inspections << Claricle::Image.from_path(path).inspection
      end

      expect(inspections)
        .to all(have_attributes(parse_status: "ok", width: 7.0,
                                meta: include("xmlns:é" => svg_ns)))
    end

    it "inspects a declared legacy encoding from content and a path" do
      source = <<~XML.encode("ISO-8859-1").b
        <?xml version="1.0" encoding="ISO-8859-1"?>
        <a·:svg xmlns:a·="#{svg_ns}" width="7" label="é"/>
      XML
      inspections = [inspect_svg(source)]
      with_svg_file.call(source) do |path|
        inspections << Claricle::Image.from_path(path).inspection
      end

      expect(inspections)
        .to all(have_attributes(parse_status: "ok", width: 7.0,
                                meta: include("xmlns:a·" => svg_ns, "label" => "é")))
    end
  end

  describe "what it does not judge" do
    # Root name, namespace and viewBox are conformance (item 03). Only
    # the detector decides whether a file is an SVG at all.
    it "inspects a well-formed non-SVG root as ok" do
      expect(inspect_svg(%(<html width="7"></html>)))
        .to have_attributes(parse_status: "ok", width: 7.0)
    end

    # The documented scope of parse_status: the root prefix, nothing
    # more. Five shapes, not one, because "malformed after the root" is
    # a family and a single example would leave the contract guessed at.
    #
    # Two assertions each, and both are needed. REXML's DOM rejecting
    # the source is what makes it malformed; without that an example
    # could quietly pass on a document that is simply well-formed.
    {
      "damage after the root" => %(<svg xmlns="%<ns>s" width="7"/><g></svg>),
      "a second root element" => %(<svg xmlns="%<ns>s" width="7"/><g/>),
      "an unclosed root" => %(<svg xmlns="%<ns>s" width="7">),
      "a mismatched end tag" => %(<svg xmlns="%<ns>s" width="7"><g></rect></svg>),
      "a truncation mid-body" => %(<svg xmlns="%<ns>s" width="7"><rect )
    }.each do |label, template|
      it "reports ok for #{label}" do
        source = format(template, ns: svg_ns)

        expect { REXML::Document.new(source) }.to raise_error(REXML::ParseException)
        expect(inspect_svg(source))
          .to have_attributes(parse_status: "ok", width: 7.0)
      end
    end
  end

  describe "the shared reader" do
    # Behavioural agreement proves nothing here: a duplicated reader
    # inside the handler passes every other example in this file. These
    # pin which reader each caller reaches -- `read_root` for the
    # handler, `root_event` for detection.
    it "is a public singleton method on Detector" do
      expect(Claricle.const_get(:Detector).singleton_class)
        .to be_public_method_defined(:read_root)
    end

    it "is what the handler consumes" do
      source = svg(%(width="7"))
      allow(Claricle.const_get(:Detector)).to receive(:read_root)
        .with(source).and_return(["svg", { "width" => "42" }])

      expect(inspect_svg(source).width).to eq(42.0)
    end

    # Detection shares the parsing `read_root` itself wraps -- the
    # bound and the ATTLIST precedence -- through `root_event`, not
    # `read_root`. It resolves its own xmlns-bearing attributes bare,
    # deliberately without `read_root`'s raw-on-failure fallback: a
    # fallback is the right answer for something about to be reported
    # as metadata, and the wrong one for deciding whether the document
    # IS an SVG in the first place.
    it "is what detection consumes" do
      detector = Claricle.const_get(:Detector)
      allow(detector).to receive(:root_event).and_return(nil)
      # The stub alone proves only that SOMETHING downstream of
      # `root_event` ran, and `read_root` is downstream of it too -- so a
      # `read_root` + `svg_root?` mutant sat on the same stub and stayed
      # green. What separates the two paths is that detection must not
      # reach `read_root`, whose raw-on-failure fallback would hide an
      # unresolvable reference instead of failing closed on it.
      expect(detector).not_to receive(:read_root)

      expect { Claricle.detect(svg("")) }.to raise_error(Claricle::UnknownFormat)
    end

    # The handler must not round-trip through a temporary file: the
    # reader takes a String, and comparing a path-born inspection to a
    # content-born one would pass a handler that quietly writes one.
    it "reads content directly, never through a temporary path" do
      image = Claricle::Image.from_content(svg(%(width="7")), format: :svg)
      received = nil
      expect(image).not_to receive(:with_path)
      # Forbidding `with_path` is not enough on its own: a mutant that
      # wrote the bytes to a Tempfile itself never touches it.
      expect(Tempfile).not_to receive(:create)
      expect(Tempfile).not_to receive(:new)
      allow(Claricle.const_get(:Detector)).to receive(:read_root)
        .and_wrap_original do |reader, source|
          received = source
          reader.call(source)
        end

      expect(handler.inspection(image).width).to eq(7.0)
      # `equal?`, not `==`. A round trip through a temporary file hands
      # back a String holding the same bytes, so the old `.with(
      # image.content)` matched it by value and stayed green through an
      # actual Tempfile. Only object identity says the reader was given
      # the image's own bytes.
      expect(received).to be(image.content)
    end

    # The reader asks for 8192 bytes. Passing `image.content` handed it
    # the whole file instead: measured on a 64.0 MiB SVG, +64.5 MiB RSS,
    # retained in @content for the lifetime of the image.
    #
    # Four weaker versions of this example were each defeated by a
    # mutation that still slurped, so it now watches the file itself:
    #
    #   * refusing File.binread -- `file.read` inside the block costs
    #     the same and never touches File.binread;
    #   * the reader's final `pos` -- `StringIO.open(File.read(path))`
    #     slurps and then answers every read and every pos identically;
    #   * that plus the yielded object's class -- reading the real File
    #     to the end, rewinding, and yielding it lands on the same pos;
    #   * counting `read`, `rewind` and `seek` -- `readpartial` and
    #     `pos = 0` take the same bytes through methods nobody watched,
    #     and so does `pread`, which needs no cursor at all.
    #
    # What survives all four: `read` is counted in bytes, and every
    # other method the file has is counted as an event that must not
    # happen at all. Naming the ones to watch is what kept losing.
    it "reads a path-born SVG without slurping the file" do
      source = svg(%(width="7"), "<rect/>" * 2048)
      taken = { read: 0, other: 0 }
      received = nil
      allow(Claricle.const_get(:Detector)).to receive(:read_root)
        .and_wrap_original do |reader, io|
          received = io
          reader.call(io)
        end

      with_svg_file.call(source) do |path|
        # After detection, which opens the file itself: its reads are
        # not the handler's and must not be counted here.
        image = Claricle::Image.from_path(path)
        watch_reads(taken)
        expect(File).not_to receive(:binread)
        expect(File).not_to receive(:read)

        expect(source.bytesize).to be > 8192
        expect(handler.inspection(image).width).to eq(7.0)
        expect(received).to be_a(File)
        expect(taken).to eq(read: 8192, other: 0)
      end
    end
  end

  describe "attribute defaults declared in a DTD" do
    # One fixture pins the ORDER of two operations: if defaults were
    # merged in raw after the explicit attributes were normalized, the
    # dimension would be nil and meta would hold the raw reference.
    it "normalizes a defaulted attribute, not just an explicit one" do
      source = %(<?xml version="1.0"?>\n) +
               %(<!DOCTYPE svg [<!ATTLIST svg width CDATA "&#49;&#48;">]>\n) +
               %(<svg xmlns="#{svg_ns}"/>)
      inspection = inspect_svg(source)

      expect(inspection.width).to eq(10.0)
      expect(inspection.meta["width"]).to eq("10")
    end
  end

  describe "errors it must not swallow" do
    # Only the parser's own encoding ArgumentError may become "failed".
    it "propagates a RuntimeError from resolution" do
      allow(REXML::Text).to receive(:unnormalize).and_raise(RuntimeError, "boom")

      expect { inspect_svg(svg(%(width="7"))) }.to raise_error(RuntimeError)
    end

    it "propagates an ArgumentError from resolution" do
      allow(REXML::Text).to receive(:unnormalize).and_raise(ArgumentError, "boom")

      expect { inspect_svg(svg(%(width="7"))) }.to raise_error(ArgumentError)
    end

    it "propagates a RuntimeError through detection too" do
      allow(REXML::Text).to receive(:unnormalize).and_raise(RuntimeError, "boom")

      expect { Claricle.detect(svg(%(width="7"))) }.to raise_error(RuntimeError)
    end

    it "propagates an ArgumentError through detection too" do
      allow(REXML::Text).to receive(:unnormalize).and_raise(ArgumentError, "boom")

      expect { Claricle.detect(svg(%(width="7"))) }.to raise_error(ArgumentError, "boom")
    end

    it "propagates an ArgumentError from the name adapter through detection" do
      root_source = Claricle.const_get(:Detector).const_get(:RootSource, false)
      allow_any_instance_of(root_source).to receive(:rewritten).and_raise(ArgumentError, "boom")
      source = %(<a·:svg xmlns:a·="#{svg_ns}"/>).encode("ISO-8859-1").b

      expect { Claricle.detect(source) }.to raise_error(ArgumentError, "boom")
    end

    it "propagates a RuntimeError from the name adapter through inspection" do
      root_source = Claricle.const_get(:Detector).const_get(:RootSource, false)
      allow_any_instance_of(root_source).to receive(:rewritten).and_raise(RuntimeError, "boom")

      expect { inspect_svg(%(<a·:svg xmlns:a·="#{svg_ns}"/>)) }
        .to raise_error(RuntimeError, "boom")
    end

    # The reader's ArgumentError rescue is for REXML's unusable encoding
    # name and nothing else. One raised while assembling attribute
    # defaults comes from the detector's own code, and reporting it as
    # "this file has no root" would hide a bug behind a tidy "failed".
    it "propagates an ArgumentError from reading the root's attributes" do
      allow(Claricle.const_get(:AttributeDefaults)).to receive(:for_root)
        .and_raise(ArgumentError, "boom")

      expect { inspect_svg(svg(%(width="7"))) }.to raise_error(ArgumentError)
    end

    # Needs a DTD: without an attlistdecl event, `collect` is never
    # called and the example would pass on any implementation.
    it "propagates one from collecting declared defaults" do
      source = %(<!DOCTYPE svg [<!ATTLIST svg width CDATA "10">]><svg xmlns="#{svg_ns}"/>)
      allow(Claricle.const_get(:AttributeDefaults)).to receive(:collect)
        .and_raise(ArgumentError, "boom")

      expect { inspect_svg(source) }.to raise_error(ArgumentError)
    end

    it "propagates one from registering declared namespaces" do
      source = %(<!DOCTYPE svg [<!ATTLIST svg width CDATA "10">]><svg xmlns="#{svg_ns}"/>)
      root_parser = Claricle.const_get(:Detector).const_get(:RootParser, false)
      allow_any_instance_of(root_parser).to receive(:register_declared_namespaces)
        .and_raise(ArgumentError, "boom")

      expect { inspect_svg(source) }.to raise_error(ArgumentError)
    end
  end

  describe "REXML global limits" do
    # Asserted on the setters, not before/after: an implementation could
    # lower a process-wide limit, call unnormalize bare, and restore it.
    it "are never written" do
      expect(REXML::Security).not_to receive(:entity_expansion_limit=)
      expect(REXML::Security).not_to receive(:entity_expansion_text_limit=)

      inspect_svg(svg(%(width="7" id="&#65;")))
    end
  end

  # lib/claricle.rb loads the registry before the detector, so relying on
  # that ordering would pass through the ordinary entry point and only
  # fail when the handler is required alone. Requires the handler file
  # and NOTHING else -- requiring `claricle` or the registry would let
  # the detector require hide in the registry and still pass.
  it "requires the detector itself" do
    script = <<~RUBY
      require "claricle/handlers/svg"
      handler = Claricle.const_get(:Handlers).const_get(:Svg).new
      # The handler asks its image for a source, not for bytes. A real
      # Claricle::Image is out of reach here: requiring it would pull in
      # the registry, which is the very thing this example refuses.
      double = Struct.new(:format, :content) do
        def with_source
          yield(content)
        end
      end
      image = double.new(:svg, %(<svg xmlns="#{svg_ns}" width="7"/>))
      print handler.inspection(image).width
    RUBY
    lib = File.expand_path("../../../lib", __dir__)
    # Open3.capture3 keeps stdout and stderr separate, so a stray stderr
    # line -- rubygems or git chattering outside a clean checkout, a
    # deprecation warning -- can never land inside the string this
    # compares with eq. Merging the streams (the previous
    # `err: %i[child out]` form) failed on any such line.
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I#{lib}", "-e", script)

    # Bundler's inherited RUBYOPT puts lib on the child's path too, so a
    # wrong -I passes here unnoticed -- and did, one directory short at
    # spec/lib. This is what makes the -I mean anything.
    expect(File).to exist(File.join(lib, "claricle", "handlers", "svg.rb"))
    expect(status).to be_success, "handler could not load alone: #{stdout}\nSTDERR: #{stderr}"
    expect(stdout).to eq("7.0")
  end

  describe "meta" do
    # read_root hands back its own hash. Handing a reference to it out of
    # an inspection lets a caller mutate what the reader produced, and
    # the model's freeze does not reach inside a Hash.
    # The handler passes the reader's hash straight through, and the copy
    # is Claricle's OWN: `Models::FreeFormHash.cast` does it explicitly,
    # which is why that type exists rather than lutaml's `:hash` -- see the
    # comment on `readable` in svg.rb. Pinned here because a caller holding
    # a reference to the reader's hash could mutate what an inspection
    # reported, and the model's freeze does not reach inside a Hash.
    it "does not share the reader's hash" do
      readers_hash = { "xmlns" => svg_ns, "width" => "7" }
      allow(Claricle.const_get(:Detector)).to receive(:read_root)
        .and_return(["svg", readers_hash])

      meta = inspect_svg(svg(%(width="7"))).meta

      # Identity and frozenness, not mutation: meta is frozen now, a
      # stronger guarantee than "a write to it does not reach the
      # reader", and the old probe raised FrozenError before it could
      # demonstrate anything.
      expect(meta).to eq(readers_hash)
      expect(meta).not_to be(readers_hash)
      expect(readers_hash).not_to be_frozen
    end
  end

  describe "references that cannot be resolved" do
    # A surrogate resolves to invalid UTF-8. It does not raise where it
    # is produced -- it detonates later, in the dimension parse or in
    # to_json -- so the raw declaration is kept instead.
    it "keeps the raw declaration for a surrogate reference" do
      inspection = inspect_svg(svg(%(width="&#xD800;")))

      expect(inspection.width).to be_nil
      expect(inspection.meta["width"]).to eq("&#xD800;")
    end

    # The attribute has to still be in meta. Dropping it would serialize
    # just as cleanly and prove nothing about the raw declaration being
    # safe to carry -- measured: filtering meta down to xmlns, width,
    # height and viewBox left this example green.
    it "serializes an attribute holding a surrogate reference" do
      inspection = inspect_svg(svg(%(id="&#xD800;")))

      expect(inspection.meta["id"]).to eq("&#xD800;")
      expect { inspection.to_json }.not_to raise_error
    end

    it "keeps the raw declaration for an out-of-range reference" do
      inspection = inspect_svg(svg(%(width="&#99999999999999999999;")))

      expect(inspection.meta["width"]).to eq("&#99999999999999999999;")
    end

    # An escaped reference means the literal text. Resolving twice would
    # turn "&amp;#x67;" into "g" and change what the document says.
    # Both halves: an escaped reference must survive as literal text,
    # and a plain one must still be resolved. Asserting only the first
    # would pass an implementation that never resolves anything.
    it "resolves a reference once and only once" do
      escaped = %(<svg xmlns="http://www.w3.org/2000/sv&amp;#x67;"/>)
      expect { Claricle.detect(escaped) }.to raise_error(Claricle::UnknownFormat)

      resolved = %(<svg xmlns="http://www.w3.org/2000/sv&#x67;"/>)
      expect(Claricle.detect(resolved)).to eq(:svg)
    end
  end

  describe "SVG's number grammar" do
    # Ruby's Float is broader: Float("1.") is 1.0 and Float("1.e2") is
    # 100.0, but SVG requires a digit after the decimal point.
    # "-2" reads as a negative NUMBER -- the grammar accepts the sign --
    # but a negative width/height is an error (see "dimensions" above),
    # so the dimension it becomes is nil, not -2.0.
    { "1." => nil, "1.e2" => nil, ".5" => 0.5, "1.5" => 1.5,
      "+2" => 2.0, "-2" => nil, "1e2" => 100.0 }.each do |declared, expected|
      it "reads #{declared.inspect} as #{expected.inspect}" do
        expect(inspect_svg(svg(%(width="#{declared}"))).width).to eq(expected)
      end
    end
  end

  describe "the bound is measured in bytes" do
    # source[0, n] counts CHARACTERS, so a multibyte prolog would let the
    # handler read past where detection stopped and the two would
    # disagree about the same file.
    it "agrees with detection on a multibyte prolog straddling it" do
      prolog = "<!--#{"é" * 4100}-->"
      source = prolog + svg(%(width="7"))

      expect(prolog.bytesize).to be > 8192
      expect(prolog.length).to be < 8192
      expect(Claricle.const_get(:Detector).read_root(source)).to be_nil
      expect { Claricle.detect(source) }.to raise_error(Claricle::UnknownFormat)
    end
  end

  describe "an encoding tag on content-born bytes" do
    # Detection normalises with `bytes.b`, so these ASCII bytes detect as
    # :svg whatever the tag says. Reading them back honoured the tag
    # instead: REXML decoded ASCII as UTF-16, the pull loop saw no events,
    # and inspection reported "failed" without raising -- the two halves
    # disagreeing silently about one string.
    %w[UTF-16LE UTF-16BE].each do |encoding|
      it "reads #{encoding}-tagged ASCII the way detection did" do
        tagged = svg(%(width="7")).dup.force_encoding(encoding)

        expect(Claricle.detect(tagged)).to eq(:svg)
        expect(inspect_svg(tagged))
          .to have_attributes(parse_status: "ok", width: 7.0)
      end
    end
  end

  # The conform operation. Every fact these pin was measured against
  # svg_conform 0.2.2 rather than read off its README -- the gemspec pins
  # `~> 0.2.2`, so a release that changes any of them fails here rather
  # than quietly changing what a report says.
  describe "conformance_report" do
    include SvgConformResults

    let(:conform_fixtures) { File.join(__dir__, "..", "..", "fixtures", "conform") }

    # A `def`, not a `let`: `let` has no arity, so `let(:x) { |name| ... }`
    # is handed the RSpec Example rather than the argument.
    def conform(name)
      handler.conformance_report(Claricle::Image.from_path(File.join(conform_fixtures, "#{name}.svg")))
    end

    # Stubs the class, not any instance: `Validator.new` is the only way
    # the mapper reaches one. The validator and everything it returns are
    # real svg_conform objects (see spec/support/svg_conform_results.rb).
    def stub_validation(errors: [], warnings: [], validity_errors: [])
      result = svg_result(errors: errors, warnings: warnings, validity_errors: validity_errors)
      allow(SvgConform::Validator).to receive(:new).and_return(svg_validator_returning(result))
    end

    # svg_conform keeps XML parse failures in its SAX handler's own
    # `@parse_errors`, which nothing ever reads -- measured, the only two
    # mentions in the gem are the initialiser and one append -- so each of
    # these three came back `valid: :yes`, no issues, CLI exit 0 before the
    # well-formedness gate went in. A conformance report calling a
    # broken file conformant is the one answer this operation must not
    # give, so the shapes are pinned rather than the mechanism.
    {
      "a mismatched end tag" => %(<svg xmlns="http://www.w3.org/2000/svg"><g></svg>),
      "a document truncated mid-attribute" => %(<svg xmlns="http://www.w3.org/2000/svg"><rect wid),
      "a second root element" => %(<svg xmlns="http://www.w3.org/2000/svg"/><svg/>)
    }.each do |shape, source|
      it "refuses #{shape} instead of reporting it conformant" do
        with_svg_file.call(source) do |path|
          report = handler.conformance_report(Claricle::Image.from_path(path))

          expect(report.valid).to eq(:no)
          expect(report.issues.map(&:code)).to eq(["svg.not_well_formed"])
        end
      end
    end

    # `not_well_formed` rescues three classes, and only `ParseException`
    # is reachable from a real fixture: measured against REXML 3.4.4,
    # `REXML::Document.new(File.read(path))` never lets a raw
    # `EncodingError` or `ArgumentError` escape -- `IOSource#read`'s own
    # `rescue Exception, NameError` swallows an internal
    # `Encoding::InvalidByteSequenceError` and the parse surfaces as
    # `ParseException: Malformed XML: No root element` instead (probed
    # with a UTF-16 BOM followed by a dangling byte, and with a bogus
    # `encoding="..."` declaration -- both wrap). Deleting `EncodingError`
    # and `ArgumentError` from the rescue clause left every other example
    # in this file green, so the three shapes above cannot stand in for
    # these two. Mocked for the same reason `errors it must not swallow`
    # mocks `REXML::Text.unnormalize` above: the class the rescue answers
    # to is what it promises, not a fixture that happens to reach it.
    {
      EncodingError => "a document Ruby cannot decode",
      ArgumentError => "an argument REXML itself rejects"
    }.each do |error_class, reason|
      it "refuses a document whose parse raises #{error_class} (#{reason})" do
        allow(REXML::Document).to receive(:new).and_raise(error_class, "boom")

        with_svg_file.call(%(<svg xmlns="http://www.w3.org/2000/svg"/>)) do |path|
          report = handler.conformance_report(Claricle::Image.from_path(path))

          expect(report.valid).to eq(:no)
          expect(report.issues.map(&:code)).to eq(["svg.not_well_formed"])
          expect(report.issues.first.message).to include("boom")
        end
      end
    end

    # Bytes that are not markup at all are deliberately NOT in that table.
    # `Image.from_path` refuses them with `UnknownFormat` before any
    # handler is chosen -- measured, the example failed with "no known
    # image signature" -- so a row here would be testing the detector
    # under a name that promises it is testing the conformance gate.
    #
    # The gate must not swallow a document svg_conform would have judged.
    # Paired with the three above, so a gate that refused everything fails
    # here and a gate that refused nothing fails there.
    it "still reaches the delegate for a well-formed document" do
      expect(conform("no_viewbox").issues.map(&:code)).to eq(%w[viewbox_required viewbox_required])
    end

    # `Profiles` caches in a CLASS VARIABLE shared with every other user of
    # the gem in this process. Clearing it repaired the profile count and
    # destroyed a host's own customisation; warming from `Svg.profiles`
    # repairs the count by ADDING, which is the only version a library
    # inside someone else's process is entitled to.
    # A PARTIALLY warm cache, which is the only arm where the warming
    # SOURCE matters. From an empty cache `available_profiles` falls
    # through to globbing the profile YAML and answers all six, so warming
    # from it looks identical to warming from the declaration -- which is
    # exactly why the whole suite stayed green against that mutant.
    # Measured: with one entry cached, the declaration restores all six and
    # `available_profiles` restores `["base"]`, reproducing the collapse
    # being repaired.
    it "still discovers every profile when the cache arrives partly warm" do
      conform("valid")
      SvgConform::Profiles.clear_cache!
      SvgConform::Profiles.get(:base)

      conform("valid")

      expect(SvgConform::Profiles.available_profiles).to match_array(
        Claricle.const_get(:Handlers).const_get(:Svg).supported_profiles
      )
    ensure
      SvgConform::Profiles.clear_cache!
    end

    it "leaves a host's own profile customisation alone" do
      SvgConform::Profiles.clear_cache!
      SvgConform::Profiles.get(:base).remove_requirement("viewbox_required")
      customised = SvgConform::Validator.new.validate_file(
        File.join(conform_fixtures, "no_viewbox.svg"), profile: :base
      ).errors

      conform("valid")

      after = SvgConform::Validator.new.validate_file(
        File.join(conform_fixtures, "no_viewbox.svg"), profile: :base
      ).errors
      expect(customised.map(&:requirement_id)).to eq([])
      expect(after.map(&:requirement_id)).to eq([])
    ensure
      SvgConform::Profiles.clear_cache!
    end

    it "reports a conformant document as valid with no issues" do
      report = conform("valid")

      expect(report).to have_attributes(format: "svg", issues: [], valid: :yes)
    end

    it "allows foreign namespace elements under an SVG root in the base profile" do
      source = <<~SVG
        <svg xmlns="#{svg_ns}" viewBox="0 0 1 1">
          <meta:data xmlns:meta="https://example.test/metadata"/>
        </svg>
      SVG
      image = Claricle::Image.from_content(source, format: :svg)

      expect(handler.conformance_report(image).issues).to be_empty
    end

    it "still rejects a root outside the SVG namespace in the base profile" do
      source = %(<svg xmlns="https://example.test/not-svg" viewBox="0 0 1 1"/>)
      image = Claricle::Image.from_content(source, format: :svg)

      expect(handler.conformance_report(image).issues.map(&:code)).to eq(["namespace"])
    end

    # A discriminating pair, not one fixture: the two differ by the single
    # `viewBox` attribute, so a mapping that reported every document clean
    # -- or every document broken -- fails one of them.
    it "reports the requirement a nonconformant document breaks" do
      report = conform("no_viewbox")

      expect(report.valid).to eq(:no)
      expect(report.issues.map(&:code).uniq).to eq(["viewbox_required"])
      expect(report.issues.map(&:severity).uniq).to eq(["error"])
    end

    # The default comes from the DECLARATION, not from a constant naming
    # `base` a second time. Today those are indistinguishable, because
    # `base` is first in the only profile declaration in the codebase --
    # measured, hardcoding `:base` in place of `.first` left all 1062
    # examples green. A subclass declaring a different order is what
    # forces the two apart.
    it "runs the first profile it declares, not a second copy of the name" do
      reordered = Class.new(Claricle.const_get(:Handlers).const_get(:Svg)) do
        profiles :svg_1_2_rfc, :base
      end

      report = reordered.new.conformance_report(
        Claricle::Image.from_path(File.join(conform_fixtures, "valid.svg"))
      )

      expect(report.profile).to eq("svg_1_2_rfc")
      # And it really ran that profile rather than merely labelling it:
      # svg_1_2_rfc refuses this fixture's colours where base passes it.
      expect(report.issues.map(&:code)).to include("color_restrictions")
    end

    it "names the file it read and the profile it ran" do
      report = conform("valid")

      expect(report.source_path).to end_with("conform/valid.svg")
      expect(report.profile).to eq("base")
      expect(report.validator_version).to eq(SvgConform::VERSION)
    end

    # D21 says a generic conform runs `base`. What this catches is the
    # profile going UNPASSED: svg_conform then runs its own default,
    # `svg_1_2_rfc`, which reports a `color_restrictions` error against
    # this very fixture. Passing it to `Validator.new` instead also works
    # -- the comment on `Svg.profiles` records why -- so this does not
    # pin the route, only that base is what ran.
    it "runs the base profile rather than svg_conform's own default" do
      expect(conform("valid").issues).to be_empty

      under_default = SvgConform::Validator.new.validate_file(
        File.join(conform_fixtures, "valid.svg")
      )
      SvgConform::Profiles.clear_cache!

      expect(under_default.errors.map(&:requirement_id)).to include("color_restrictions")
    end

    # `Profiles.available_profiles` collapses to just the profile last
    # validated with, so a process that conformed one file would answer a
    # later `--profile` check against a list of one. Measured on 0.2.2:
    # six before, `[:base]` after, six again once the cache is cleared.
    it "leaves every profile still discoverable afterwards" do
      SvgConform::Profiles.clear_cache!
      before = SvgConform::Profiles.available_profiles

      conform("valid")

      expect(before.length).to be > 1
      expect(SvgConform::Profiles.available_profiles).to match_array(before)
    end

    # A failure must not leave the profile list short. Nothing CLEARS the
    # cache any more -- warming replaced that -- so what this pins is that
    # the warm happens before the work that can fail, and therefore
    # survives it.
    #
    # It raises AFTER the validation on purpose. svg_conform resolves the
    # profile before it parses anything, so a stub raising from
    # `Validator.new` never reaches the interesting step at all; raising
    # from `Models::Report.new` puts the failure on the far side of a real
    # validation. Measured at that point, the cache holds all six.
    it "leaves every profile discoverable when the report cannot be built" do
      SvgConform::Profiles.clear_cache!
      before = SvgConform::Profiles.available_profiles
      allow(Claricle::Models::Report).to receive(:new).and_raise(RuntimeError, "boom")

      expect { conform("valid") }.to raise_error(RuntimeError, "boom")
      expect(SvgConform::Profiles.available_profiles).to match_array(before)
    end

    # svg_conform leaves `severity` nil on most issues -- its own
    # `ValidationIssue#initialize` defaults it, and neither `add_warning`
    # nor `add_notice` passes one -- so `type` has to be the fallback.
    # `:validity_error` is the odd one out: it is a SEVERITY that means
    # error, filed under a third bucket while still stamped `type: :error`.
    # The first three rows are the ones that DISCRIMINATE, and the table
    # is worth nothing without them: every row where severity and type
    # agree is satisfied by reading either field, so a table of only those
    # would pass a mapping that ignored severity entirely. Measured -- with
    # only the agreeing rows, dropping `raw.severity ||` left the suite
    # green.
    {
      { severity: :warning, type: :error } => "warning",
      { severity: :info, type: :error } => "info",
      { severity: :validity_error, type: :error } => "error",
      { severity: nil, type: :warning } => "warning",
      { severity: nil, type: :info } => "info",
      { severity: :error, type: :error } => "error"
    }.each do |raw, expected|
      it "maps severity #{raw[:severity].inspect} / type #{raw[:type].inspect} to #{expected}" do
        stub_validation(
          errors: [svg_issue(raw[:type], "some_requirement", severity: raw[:severity])]
        )

        expect(conform("valid").issues.map(&:severity)).to eq([expected])
      end
    end

    # The same mapping through the real validator, on the three
    # (severity, type) shapes real input is measured to produce. Each
    # fixture/profile pair is the one that produced it.
    {
      ["conform", "no_viewbox", :base, "viewbox_required"] => "error",
      ["convert", "clip_path_attribute", :"metanorma-sample", "id_references"] => "error",
      ["convert", "root_style_rect", :svg_1_2_rfc, "style_promotion"] => "info"
    }.each do |(dir, name, profile, code), expected|
      it "maps real #{code} (#{profile}) to #{expected}" do
        path = File.join(__dir__, "..", "..", "fixtures", dir, "#{name}.svg")
        issues = handler.conformance_report(Claricle::Image.from_path(path), profile: profile).issues

        expect(issues.select { |issue| issue.code == code }.map(&:severity).uniq).to eq([expected])
      end
    end

    # A type svg_conform grows past the three it has today. Reporting it
    # as an error is the choice that cannot understate a finding; dropping
    # it is the one outcome a report must never have.
    it "reports an unknown issue type rather than dropping it" do
      stub_validation(validity_errors: [svg_issue(:something_new, "future_requirement")])

      expect(conform("valid").issues.map { |issue| [issue.severity, issue.code] })
        .to eq([%w[error future_requirement]])
    end

    # All three buckets, in svg_conform's own order. Reading `errors`
    # alone would silently drop a warning, and `ValidationResult` keeps
    # the three apart rather than merging them.
    it "collects errors, warnings and validity errors alike" do
      stub_validation(
        errors: [svg_issue(:error, "an_error")],
        warnings: [svg_issue(:warning, "a_warning")],
        validity_errors: [svg_issue(:error, "a_validity_error")]
      )

      expect(conform("valid").issues.map(&:code))
        .to eq(%w[an_error a_warning a_validity_error])
    end

    # nil rather than an all-nil Location. svg_conform reads line and
    # column off the issue's node, and the SAX path leaves both nil on
    # every issue measured, so a Location would be a position nobody
    # reported.
    it "carries no location when the issue reports no position" do
      expect(conform("no_viewbox").issues.map(&:location)).to eq([nil, nil])
    end

    # BOTH absent is the only shape that means "no position". One present
    # and one absent still locates the issue, and `&&` versus `||` is the
    # whole difference -- measured, `||` survived every other example here.
    [
      { line: 4, column: 11 },
      { line: 4, column: nil },
      { line: nil, column: 11 }
    ].each do |position|
      it "carries a location when the issue reports #{position.compact.keys.join(" and ")}" do
        stub_validation(errors: [svg_issue(:error, "positioned", **position)])

        expect(conform("valid").issues.first.location).to have_attributes(**position)
      end
    end
  end

  # The three edges item 04 wires from this handler: svg -> eps and svg -> ps
  # through vectory/postsvg (feat/convert-svg-to-eps-ps), plus svg -> emf
  # through vectory (this task). Mirrors metafile_spec.rb's own "#convert"
  # block, adapted for :svg being a REAL source format here (metafile's is
  # always "unknown"; svg's classification is real).
  describe "#convert" do
    def convert_fixture(name)
      File.join(__dir__, "..", "..", "fixtures", "convert", "#{name}.svg")
    end

    def convert_image(name)
      Claricle::Image.from_path(convert_fixture(name))
    end

    # Measured once against the real fixture, not guessed: without these,
    # swapping CONVERT_TARGET_METHODS leaves every example in a bare loop
    # green, because none of them looked at the bytes themselves (spec-
    # auditor's High, feat/convert-emf-edges). The emf marker runs through
    # the fixed header up to and including the " EMF" signature, the same
    # boundary metafile_spec.rb's own svg-target marker uses in reverse.
    def content_marker_for(target)
      {
        eps: "%!PS-Adobe-3.0 EPSF-3.0\n%%Creator: Postsvg 0.3.0\n",
        ps: "%!PS-Adobe-3.0\n%%Creator: Postsvg 0.3.0\n",
        emf: "\x01\x00\x00\x00X\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00d\x00\x00\x00" \
             "2\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00U\n\x00\x00*\x05\x00\x00 EMF"
      }.fetch(target)
    end

    # emf's own :lossless verdict was WITHDRAWN by this task (lossiness.rb's
    # RULES[:emf][:kept]) -- basic_shape's `kept:` claim was measured against
    # postsvg, not vectory's separate EMF writer, and that writer does not
    # honour the same SVG-default semantics (Codex finding on this branch).
    # rect_and_line carries only explicit fill/stroke, so it hits none of the
    # defaults that are actually wrong, but the classifier has no way to tell
    # "explicit" from "default" for basic_shape, so it answers `unknown` for
    # every basic_shape document going to :emf now, correct or not.
    { eps: "lossless", ps: "lossless", emf: "unknown" }.each do |target, verdict|
      it "converts rect_and_line to #{target}, #{verdict}" do
        conversion = handler.convert(convert_image("rect_and_line"), to: target)

        expect(conversion).to be_a(Claricle::Models::Conversion)
        expect(conversion.content).not_to be_empty
        expect(conversion).to have_attributes(
          source_format: "svg",
          target_format: target.to_s,
          lossiness: verdict
        )
        expect(conversion.content).to start_with(content_marker_for(target))
      end
    end

    it "does not confuse ps output for eps, despite the shared PS-Adobe prefix" do
      ps_content = handler.convert(convert_image("rect_and_line"), to: :ps).content

      expect(ps_content).not_to start_with("%!PS-Adobe-3.0 EPSF")
    end

    # emf's own loss rules (lossiness.rb's RULES) list gradient and
    # clip_path but not embedded_raster -- unlike POSTSCRIPT_RULE, which
    # lists all three -- so embedded_raster -> emf is measured separately
    # below rather than folded into this loop.
    %i[eps ps emf].each do |target|
      it "classifies gradient_linear -> #{target} as lossy, a real classification (not metafile's always-unknown)" do
        conversion = handler.convert(convert_image("gradient_linear"), to: target)

        expect(conversion.lossiness).to eq("lossy")
      end
    end

    %i[eps ps].each do |target|
      it "classifies embedded_raster -> #{target} as lossy, a real classification (not metafile's always-unknown)" do
        conversion = handler.convert(convert_image("embedded_raster"), to: target)

        expect(conversion.lossiness).to eq("lossy")
      end
    end

    it "classifies embedded_raster -> emf as lossy, because a linked image is dropped by the emf writer" do
      conversion = handler.convert(convert_image("embedded_raster"), to: :emf)

      expect(conversion.lossiness).to eq("lossy")
    end

    it "converts a content-born image, with source_path nil" do
      content = File.binread(convert_fixture("rect_and_line"))
      image = Claricle::Image.from_content(content, format: :svg)

      conversion = handler.convert(image, to: :eps)

      expect(conversion.source_path).to be_nil
    end

    it "carries the source path through for a path-born image" do
      conversion = handler.convert(convert_image("rect_and_line"), to: :eps)

      expect(conversion.source_path).to eq(convert_fixture("rect_and_line"))
    end

    it "leaves output_path nil, for the caller to fill in once written" do
      conversion = handler.convert(convert_image("rect_and_line"), to: :eps)

      expect(conversion.output_path).to be_nil
    end

    # spec-auditor (this branch): my own earlier deletion here believing
    # base_spec.rb:187-215 + registry_spec.rb's convert_targets_for pin
    # already covered this was WRONG, proven by construction -- removing
    # ONLY the `unless self.class.convert_targets.include?(to)` guard at
    # svg.rb:107 left every other spec green, and the call raised a
    # leaked `ConversionError: KeyError: key not found` instead of
    # `UnsupportedFormat`. base_spec.rb only exercises Base's own stub via
    # an anonymous subclass, never Svg#convert; the registry pin only
    # reads the class-level declaration, not the runtime guard. Restored,
    # mirroring metafile_spec.rb:1262-1264's own equivalent test.
    # :emf dropped from this list by this task -- it is now a declared
    # target (CONVERT_TARGET_METHODS/convert_to above) and has its own
    # passing coverage in the loops above instead.
    %i[svg].each do |target|
      it "refuses a target it does not declare (:#{target})" do
        expect { handler.convert(convert_image("rect_and_line"), to: target) }
          .to raise_error(Claricle::UnsupportedFormat, /:svg is not supported for convert to :#{target}/)
      end
    end

    # utf16_gradient.svg is a real, permanent input-shape failure --
    # Nokogiri (via vectory) rejects what Claricle's own detector/REXML
    # accept as :svg -- with no equivalent fix, unlike the cold-process
    # NameError below. Built content-born with an explicit format: the
    # UTF-16 bytes are exactly what Claricle's OWN signature detector
    # cannot identify (Claricle::UnknownFormat) -- a different failure
    # from the one this example is pinning, which is vectory's own
    # Nokogiri-based parse rejecting bytes Claricle's detector/REXML
    # already accepted as :svg.
    #
    # One example per target, not because the rescue arm differs today --
    # spec-auditor proved by construction that calling convert_content
    # with a target outside CONVERT_TARGET_METHODS entirely still raises
    # the identical error, because Vectory::Svg.from_content(content)
    # fails and short-circuits before `to` is ever consulted, so both
    # targets exercise one identical path right now -- but as a
    # deliberate guard: keep both, they become the only check that
    # catches a future postsvg/vectory version that makes per-target
    # parsing diverge.
    %i[eps ps emf].each do |target|
      it "wraps a delegate parse failure as ConversionError, through the real chain (to: #{target})" do
        content = File.binread(convert_fixture("utf16_gradient"))
        image = Claricle::Image.from_content(content, format: :svg)

        expect { handler.convert(image, to: target) }
          .to raise_error(Claricle::ConversionError, /Vectory::ParsingError/)
      end
    end

    # multi-agent-review's Medium on feat/convert-emf-edges, applied here
    # too: reading the whole file into memory before any bound was
    # checked. stub_const keeps the test fast -- crossing the real 200MiB
    # limit needs no real 200MiB file, only a limit small enough for an
    # ordinary string to exceed it.
    it "refuses content over the convert byte limit before reaching the delegate" do
      stub_const("Claricle::Handlers::Svg::MAX_CONVERT_BYTES", 10)
      oversized = Claricle::Image.from_content("x" * 11, format: :svg)

      expect { handler.convert(oversized, to: :eps) }
        .to raise_error(Claricle::ConversionError, /exceeds the 10-byte convert limit/)
    ensure
      Claricle.const_get(:Handlers).const_get(:Svg).send(:private_constant, :MAX_CONVERT_BYTES)
    end

    # Codex's Medium on feat/convert-emf-edges, applied here too: the cap
    # has to bound the READ, not just the delegate call. A content-born
    # image is already fully in memory before #convert ever runs, so only
    # a path-backed image can prove the fix.
    it "refuses a path-backed file over the convert byte limit without reading it whole" do
      stub_const("Claricle::Handlers::Svg::MAX_CONVERT_BYTES", 10)
      Tempfile.create(["oversized", ".svg"]) do |file|
        file.binmode
        file.write("x" * 11)
        file.flush
        image = Claricle::Image.new(format: :svg, path: file.path)

        expect { handler.convert(image, to: :eps) }
          .to raise_error(Claricle::ConversionError, /10-byte convert limit/)
        expect(image.instance_variable_get(:@content)).to be_nil
      end
    ensure
      Claricle.const_get(:Handlers).const_get(:Svg).send(:private_constant, :MAX_CONVERT_BYTES)
    end

    # Proves the load-order fix (Postsvg::Model::Operators.load_all! at
    # svg.rb's file-load time) actually holds, in a genuinely fresh
    # process -- not just that this handler's own rescue could have
    # caught the NameError. Follows this file's own real, already-passing
    # IO.popen idiom (see "requires the detector itself" above), not
    # Open3, which is not used anywhere in this repo.
    %i[eps ps].each do |target|
      it "converts embedded_raster.svg to #{target} in a genuinely fresh process" do
        script = <<~RUBY
          require "claricle"
          image = Claricle::Image.from_content(
            File.binread(#{convert_fixture("embedded_raster").inspect}), format: :svg
          )
          handler = Claricle.const_get(:Handlers).const_get(:Svg).new
          conversion = handler.convert(image, to: :#{target})
          print conversion.lossiness
        RUBY
        lib = File.expand_path("../../../lib", __dir__)
        # Separate streams, as in the load-alone example above: leptris
        # warns on stderr when a platform gem lacks the native layer for
        # this Ruby, and a merged stream fails eq on that line.
        stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I#{lib}", "-e", script)

        expect(status).to be_success, "fresh-process conversion failed: #{stdout}\nSTDERR: #{stderr}"
        expect(stdout).to eq("lossy")
      end
    end
  end

  # Claricle's own structural pre-pass (D23). Whole-document, unlike
  # `inspection` above, which is scoped to the root prefix.
  describe "the structural scan" do
    let(:scanner) do
      Claricle.const_get(:Handlers).const_get(:Svg).const_get(:Structure, false)
    end

    def scan(source)
      scanner.scan(source)
    end

    def scan_file(source)
      Tempfile.create(["scan", ".svg"]) do |file|
        file.binmode
        file.write(source)
        file.flush
        File.open(file.path, "rb") { |io| scanner.scan(io) }
      end
    end

    # One declaration, one reference, so a resolving parser inlines the
    # target's markup and the verdict changes.
    def system_entity_document(target)
      %(<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY x SYSTEM "#{target}">]>) +
        %(<svg xmlns="#{svg_ns}">&x;</svg>)
    end

    # Drains the pull parser the way the scan does, so an example can say
    # "REXML itself raises nothing here" without duplicating the loop.
    def drain(source)
      parser = REXML::Parsers::BaseParser.new(source.dup.force_encoding(Encoding::UTF_8))
      loop { break if parser.pull[0] == :end_document }
    end

    # GC is DISABLED across the measurement, not run after it. Measured:
    # with a trailing `GC.start` a mutant that built a whole DOM inside the
    # scan and dropped it scored zero, because the tree was collected
    # before it was counted. Disabling GC counts every Element the work
    # created, retained or not.
    def elements_created
      GC.start
      GC.disable
      before = ObjectSpace.each_object(REXML::Element).count
      yield
      ObjectSpace.each_object(REXML::Element).count - before
    ensure
      GC.enable
    end

    # The final entity expands to MARKUP, so a parser that expanded the
    # chain would produce a document this scan judges differently. Without
    # that the bomb is indistinguishable from ordinary text.
    def billion_laughs
      entities = ("a".."f").each_cons(2).map do |from, to|
        %(<!ENTITY #{to} "#{"&#{from};" * 10}">)
      end.join
      %(<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY a "</svg><g/>">#{entities}]>) +
        %(<svg xmlns="#{svg_ns}">&f;</svg>)
    end

    def triples(issues)
      issues.map { |issue| [issue.severity, issue.code, issue.message] }
    end

    def pairs(issues)
      issues.map { |issue| [issue.severity, issue.code] }
    end

    # Built here rather than as fixtures: each is one line and the point
    # of each is its shape, which a binary file would hide.
    def utf16_document
      ("\xFF\xFE".b + %(<?xml version="1.0" encoding="UTF-16"?><svg xmlns="#{svg_ns}"/>)
        .encode("UTF-16LE").b)
    end

    def latin1_document
      %(<?xml version="1.0" encoding="ISO-8859-1"?><svg xmlns="#{svg_ns}" id="café"/>)
        .encode("ISO-8859-1").b
    end

    def sound_documents
      {
        "a minimal root" => %(<svg xmlns="#{svg_ns}" width="7"/>),
        "a prolog, a body and a trailing comment" =>
          %(<?xml version="1.0"?><!DOCTYPE svg><svg xmlns="#{svg_ns}"><g><rect/></g></svg><!--t-->),
        "a multibyte root name" => %(<漢 xmlns="#{svg_ns}"/>),
        "UTF-16 with a BOM" => utf16_document,
        "a UTF-8 BOM" => ("\xEF\xBB\xBF".b + %(<svg xmlns="#{svg_ns}"/>).b),
        "a declared ISO-8859-1 encoding" => latin1_document,
        "an undeclared entity reference" => %(<svg xmlns="#{svg_ns}">&nope;</svg>)
      }
    end

    # `code` and the DOM co-assertion, not the exact prose: the gemspec
    # pins rexml at `~> 3.4.4`, which admits 3.4.5+, and a consumer
    # resolves fresh rather than from our lock. The anchor is what the
    # message must keep saying; the wording is REXML's to change.
    def malformed_documents
      {
        "damage after the root" => [%(<svg xmlns="#{svg_ns}"/><g></svg>), /extra tag/i, true],
        "a mismatched end tag" => [%(<svg xmlns="#{svg_ns}"><g></rect></svg>), /end tag/i, true],
        "an unclosed root" => [%(<svg xmlns="#{svg_ns}">), /end tag/i, true],
        "a truncation mid-body" => [%(<svg xmlns="#{svg_ns}"><rect ), /attribute/i, true],
        "an unbound namespace prefix" => [%(<z:svg xmlns="#{svg_ns}"/>), /prefix/i, true],
        "a stray end tag" => [%(</svg>), /end tag/i, true],
        "whitespace alone" => ["   \n ", /no root element/i, true],
        # No DOM co-assertion: measured, `REXML::Document.new("")`
        # ACCEPTS an empty document where `("   ")` raises. The row is
        # otherwise identical to the whitespace one above.
        "no document at all" => ["", /no root element/i, false]
      }
    end

    it "reports no issue for a structurally sound document" do
      sound_documents.each do |label, source|
        expect(scan(source.b)).to eq([]), "expected #{label} to be sound"
      end
    end

    it "reports exactly one error issue naming a malformed document's failure" do
      malformed_documents.each do |label, (source, anchor, dom_rejects)|
        expect { REXML::Document.new(source) }.to raise_error(REXML::ParseException) if dom_rejects

        issues = scan(source.b)
        expect(pairs(issues)).to eq([["error", "svg.not_well_formed"]]), "for #{label}"
        expect(issues.first.message).to match(anchor), "for #{label}"
      end
    end

    # Four of the five shapes are invisible to the pull parser, so this
    # verdict is Claricle's own arithmetic rather than a forwarded REXML
    # error -- which is why each row asserts the parser stays quiet.
    it "reports a second root element the pull parser accepts" do
      [%(<svg xmlns="#{svg_ns}"/><g/>), %(<svg xmlns="#{svg_ns}"></svg><g/>),
       %(<svg xmlns="#{svg_ns}"/><svg xmlns="#{svg_ns}"/>),
       %(<svg xmlns="#{svg_ns}"/> <g/>)].each do |source|
        expect { drain(source) }.not_to raise_error
        expect(triples(scan(source.b)))
          .to eq([["error", "svg.multiple_root_elements", "document has 2 root elements"]])
      end
    end

    # The count itself, not merely the fact of a second root: with only
    # the two-root rows above, hardcoding "2" in the message leaves
    # every example green.
    it "counts the roots it found rather than reporting a fixed number" do
      expect(triples(scan(%(<svg xmlns="#{svg_ns}"/><g/><g/>).b)))
        .to eq([["error", "svg.multiple_root_elements", "document has 3 root elements"]])
    end

    # The one second-root shape REXML does catch, so the counter above
    # cannot be the only thing keeping that example green.
    it "reports the second-root shape REXML rejects as malformed instead" do
      source = %(<svg xmlns="#{svg_ns}"/><g></g>)

      expect { drain(source) }.to raise_error(REXML::ParseException)
      expect(pairs(scan(source.b))).to eq([["error", "svg.not_well_formed"]])
    end

    # The D23 hole: svg_conform's `base` profile returns zero errors for
    # raw binary, and UTF-32 was measured passing every profile silently.
    # Refusal only -- the code differs by byte order, measured, so an
    # exact-triple table here would be a one-shape generalisation.
    it "refuses UTF-32 and raw binary while accepting the encodings SVG allows" do
      body = %(<svg xmlns="#{svg_ns}"/>)
      refused = {
        "UTF-32BE with a BOM" => ("\x00\x00\xFE\xFF".b + body.encode("UTF-32BE").b),
        "UTF-32LE with a BOM" => ("\xFF\xFE\x00\x00".b + body.encode("UTF-32LE").b),
        "UTF-32BE with no BOM" => body.encode("UTF-32BE").b,
        "UTF-32LE with no BOM" => body.encode("UTF-32LE").b,
        "a real PNG" => File.binread(File.join(__dir__, "..", "..", "fixtures", "detector", "valid.png")),
        "random bytes" => Random.new(7).bytes(512)
      }
      refused.each do |label, source|
        # Either code is a refusal; which one a given file gets is
        # REXML's decision, pinned per shape in the examples below.
        expect(pairs(scan(source))).to eq([["error", "svg.encoding_unusable"]])
          .or(eq([["error", "svg.not_well_formed"]])), "expected #{label} refused"
      end
      sound_documents.each_value { |source| expect(scan(source.b)).to eq([]) }
    end

    # Binary REXML cannot decode is an ENCODING failure, not a
    # well-formedness one, and it arrives as an ArgumentError wrapped in
    # a ParseException. Not every binary file takes this route -- across
    # nine shapes, seven do and two decode far enough to fail as markup
    # instead -- so these two fixtures are pinned by name rather than
    # "raw binary" as a class.
    #
    # Three wrong implementations fail this: `.lines.first` yields
    # "#<ArgumentError: ...>", the bare `to_s` yields "Exception
    # parsing", and routing on the exception class alone yields
    # svg.not_well_formed.
    it "calls raw binary an encoding failure, in Claricle's own words" do
      png = File.binread(File.join(__dir__, "..", "..", "fixtures", "detector", "valid.png"))

      [png, Random.new(7).bytes(512)].each do |source|
        expect(triples(scan(source)))
          .to eq([["error", "svg.encoding_unusable", "SVG source is not decodable text"]])
      end
    end

    # A regex anchor, not REXML's exact prose: the gemspec pins rexml at
    # `~> 3.4.4`, which admits 3.4.5+, and a consumer resolves fresh.
    # The same undecodable-bytes failure reaches `scan` in two different
    # shapes, and which one depends only on WHERE inside REXML it was
    # raised -- its `pull_event` wraps one region and the prolog sits
    # outside it. Both rows matter: every other encoding fixture in this
    # file raises in the PROLOG and so arrives BARE, which means none of
    # them can tell "catches a bare EncodingError" apart from "catches
    # any EncodingError". The 9-byte row raises after a start tag, so it
    # arrives WRAPPED in a ParseException whose prose is the useless
    # "Exception parsing".
    {
      "bare, truncated in the prolog" => "\xFF\xFE<\x00?\x00x\x00 \x00>\x00\x00".b,
      "wrapped, truncated after a start tag" => ("\xFF\xFE".b + "<svg>\x00\xD8".b)
    }.each do |label, source|
      it "returns an encoding issue for bytes #{label}" do
        expect(pairs(scan(source))).to eq([["error", "svg.encoding_unusable"]])
        expect(pairs(scan_file(source))).to eq([["error", "svg.encoding_unusable"]])
        expect(scan(source).first.message).to eq("SVG source is not decodable text")
      end
    end

    it "names an unusable declared encoding separately from a malformed document" do
      source = %(<?xml version="1.0" encoding="not-a-charset"?><svg/>)

      issues = scan(source.b)
      expect(pairs(issues)).to eq([["error", "svg.encoding_unusable"]])
      expect(issues.first.message).to match(/not-a-charset/)
    end

    # The declared encoding NAME is document content, so it is
    # attacker-controlled, and it reaches `issue` by a different route
    # than a parse failure does. Without the bound at the funnel this
    # message measured 100,018 characters.
    # Three scripts, because on ASCII a byte bound and a character bound
    # are indistinguishable -- both read 200/200 -- so an ASCII-only
    # example leaves a byteslice implementation green on the very route
    # this bound was added for.
    it "bounds the message on the encoding route too, not just the parse route" do
      { "ASCII" => "x", "CJK" => "漢", "astral" => "\u{1F600}" }.each do |script, char|
        source = %(<?xml version="1.0" encoding="#{char * 100_000}"?><svg/>)

        issues = scan(source.b)
        message = issues.first.message

        expect(pairs(issues)).to eq([["error", "svg.encoding_unusable"]]), "for #{script}"
        expect(message.length).to eq(200), "for #{script}"
        expect(message).to start_with("Bad encoding name "), "for #{script}"
        expect(message).to be_valid_encoding, "for #{script}"
      end
    end

    # REXML's "first line" bounds LINES, not bytes. For these 50,000
    # character rows the untruncated diagnostic measures 50,027 bytes in
    # ASCII, 150,027 in CJK and 200,026 in astral. The cap counts
    # CHARACTERS, so the surviving byte count stays script-dependent --
    # 200, 548 and 725 respectively -- and a fixed multiplier would be
    # wrong. byteslice is deliberately not used; it split a CJK
    # codepoint and Models::Issue then refused the value outright.
    #
    # The exact length is asserted TOGETHER WITH the diagnostic prefix,
    # and both are needed. Every diagnostic here runs past 200
    # characters, so `== 200` is the stronger bound and it alone kills a
    # byteslice truncation (fewer than 200 CHARACTERS in CJK) and a
    # wrong limit. But it passes a truncation keeping the LAST 200
    # characters, which leaves a message that is entirely
    # attacker-supplied with the diagnostic gone -- measured, that
    # mutant survives the length assertion and dies on the prefix.
    #
    # Length is the symptom; the surviving prefix is the property.
    # Relaxing this to `<= 200` was tried and reverted: it revived both
    # mutants the exact length was catching. The prefix is REXML's own
    # wording, so this pins a dependency claim too -- it goes red if
    # that wording changes under us.
    it "bounds the message in characters, keeping it valid in every script" do
      {
        "ASCII" => ["a", "Missing attribute equal: <"],
        "CJK" => ["漢", "Missing attribute equal: <"],
        # U+1F600 used to fail as "Invalid attribute name" under REXML's
        # narrower live NAME grammar; `Detector.canonical_source` (wired
        # in below) widens matching to REXML's own published
        # NCNAME_STR/NAME/NMTOKEN, under which this astral character is a
        # valid NameChar, so parsing proceeds past the name and fails on
        # the next token instead, same as the other two scripts.
        "astral" => ["\u{1F600}", "Missing attribute equal: <"]
      }.each do |script, (char, anchor)|
        source = %(<svg xmlns="#{svg_ns}"><rect #{char * 50_000})

        message = scan(source.b).first.message
        expect(message.length).to eq(200), "for #{script}"
        expect(message).to start_with(anchor), "for #{script}"
        expect(message).to be_valid_encoding, "for #{script}"
        expect(message.bytesize).to be <= 800, "for #{script}"
      end
    end

    # Control characters are NOT stripped here. `Cli::Presenter::CONTROL`
    # already escapes them for every rendered row, over a wider set --
    # it covers U+2028 and U+2029, which `[[:cntrl:]]` does not match, so
    # a second copy here would be the weaker of two rules for one thing.
    # It would also destroy the character where the render layer escapes
    # it, breaking the contract that `--json` carries the true value.
    #
    # Asserted on the CHARACTER, not on `lines.size`: `String#lines`
    # splits on newline only, so a live U+2028 passes `lines.size == 1`
    # and no such example could ever catch it.
    it "carries the document's own text through, as meta does" do
      [10.chr, 27.chr, "\u2028", "\u2029"].each do |char|
        message = scan(%(<?xml version="1.0" encoding="a#{char}b"?><svg/>).b).first.message

        expect(message).to include("a#{char}b"), "for #{char.inspect}"
      end
    end

    # Both directions, and asserted as a PROPERTY rather than as a list
    # of forbidden routes. Naming the calls to watch is a losing shape --
    # `svg_spec.rb` already records it losing three times above, and a
    # fetch through Net::HTTP, Socket, IO.popen or any helper nobody
    # thought to name would sail past an enumerated hook list.
    #
    # So every hostile row would report a DIFFERENT verdict if the scan
    # resolved what it points at -- by any route, from a file, over a
    # socket, or from the internal subset. Most rows get there by
    # declaring an entity whose replacement text is MARKUP that breaks
    # well-formedness.
    #
    # The external-DTD row is the exception and earns its place by
    # working differently. Measured: neither the document nor the canary
    # file contains an `<!ENTITY` declaration, and `&x;` is referenced
    # undeclared. So what this row pins is that the subset is never
    # FETCHED -- witnessed by the canary never reaching the message and
    # by the File/IO wrappers below staying unhit -- rather than that a
    # declared entity is never expanded.
    #
    # A scan that never parsed at all fails the ordinary rows below.
    # Only a parser that reads the document and resolves nothing returns
    # [] for every row. The hooks stay as a supplement, not the
    # assertion.
    it "never fetches an external entity and never expands one" do
      canary = "#{Dir.tmpdir}/claricle-canary-#{Process.pid}.txt"
      # Markup, so inlining it is observable, plus a canary string so a
      # leak into the message is observable too.
      File.write(canary, %(</svg><g/>TOP-SECRET-CANARY))
      hits = []
      [[File, :open], [File, :read], [File, :binread], [IO, :read]].each do |mod, name|
        allow(mod).to receive(name).and_wrap_original do |original, *args, &block|
          hits << "#{mod}.#{name}"
          original.call(*args, &block)
        end
      end
      expect(REXML::Security).not_to receive(:entity_expansion_limit=)
      expect(REXML::Security).not_to receive(:entity_expansion_text_limit=)

      hostile = {
        "a SYSTEM file entity" => system_entity_document("file://#{canary}"),
        "a SYSTEM http entity" => system_entity_document("http://127.0.0.1:1/a"),
        "an external DTD subset" =>
          %(<?xml version="1.0"?><!DOCTYPE svg SYSTEM "file://#{canary}"><svg xmlns="#{svg_ns}">&x;</svg>),
        "a parameter entity" =>
          %(<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY % p SYSTEM "file://#{canary}"> %p;]><svg xmlns="#{svg_ns}"/>),
        "an internal entity holding markup" =>
          %(<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY x "</svg><g/>">]><svg xmlns="#{svg_ns}">&x;</svg>),
        "a billion-laughs bomb ending in markup" => billion_laughs
      }
      begin
        hostile.each do |label, source|
          issues = scan(source.b)
          # Resolving the entity by ANY route inlines `</svg><g/>` and
          # the verdict changes. This is the assertion.
          # Canary first: with the emptiness assertion ahead of it the
          # example aborts on failure and this line never runs, so it
          # would only ever test the string "[]", which cannot contain
          # the canary. Proven by a mutant that leaks the fetched file
          # into the message -- reordered, this line names the leak.
          expect(triples(issues).to_s).not_to include("TOP-SECRET-CANARY")
          expect(issues).to eq([]), "expected #{label} left unresolved, got #{triples(issues).inspect}"
        end
        # The other direction: a scan that simply never parses would also
        # return [] above, so ordinary content must still be judged.
        expect(scan(%(<svg xmlns="#{svg_ns}">a &amp; b &#65;</svg>).b)).to eq([])
        expect(pairs(scan(%(<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY x "y">]><svg xmlns="#{svg_ns}">&x;</g>).b)))
          .to eq([["error", "svg.not_well_formed"]])
        expect(hits).to eq([])
        expect(File.read(canary)).to eq(%(</svg><g/>TOP-SECRET-CANARY))
      ensure
        FileUtils.rm_f(canary)
      end
    end

    # The property that separates this from the rejected DOM route, and
    # the only one that survives the ruling permitting a whole-file read.
    # Not a mock, so verify_partial_doubles cannot hollow it out; not a
    # named-class refusal; not bytes-consumed.
    it "never builds a document tree, where the DOM builds one per element" do
      source = %(<svg xmlns="#{svg_ns}">#{"<rect/>" * 1000}</svg>).b

      scanned = elements_created { scan(source) }
      built = elements_created { REXML::Document.new(source.dup.force_encoding(Encoding::UTF_8)) }

      expect(scanned).to eq(0)
      expect(built).to be > 1000
      expect(elements_created { scan(%(<svg xmlns="#{svg_ns}"><g></rect></svg>).b) }).to eq(0)
    end
    # Every other example here feeds an unfrozen `source.b`, a shape
    # production never supplies: `Image#with_source` yields the frozen
    # `@content` (`image.rb:138` freezes it, `:212` yields it). Dropping
    # the `dup` in `tagged` leaves the whole suite green and raises
    # FrozenError on the only input shape that actually occurs, so the
    # mutation matrix cannot see it -- it varies the code while holding
    # the inputs fixed, and the inputs are the wrong shape.
    it "scans the frozen bytes a real image supplies, without retagging them" do
      image = Claricle::Image.from_content(%(<svg xmlns="#{svg_ns}" width="7"/>), format: :svg)

      issues = image.with_source { |source| scanner.scan(source) }

      expect(issues).to eq([])
      expect(image.content).to be_frozen
      expect(image.content.encoding).to eq(Encoding::BINARY)
    end

    # A String and a real File must not disagree. The multibyte-root row
    # is what pins the encoding retag: both arms arrive binary-tagged --
    # `Image#initialize` normalises content to ASCII-8BIT and a path is
    # opened "rb" -- and without the retag that row alone goes red.
    #
    # `large_sound_document` matters specifically: every other row here is
    # under 100 bytes, so a mutant that capped the IO arm's read at 8192
    # bytes -- the exact bound `Detector.read_root` uses elsewhere in this
    # file -- would pass every one of them. 21046 bytes is comfortably past
    # that bound and past `inspection`'s own 8192-byte prefix read, so a
    # regression toward that bound truncates a genuinely well-formed
    # document mid-element and the IO arm reports it broken while the
    # String arm still reports it sound -- the two arms disagree, which is
    # exactly what this example exists to catch. Do not shrink it.
    def large_sound_document
      %(<svg xmlns="#{svg_ns}">#{"<rect/>" * 3000}</svg>)
    end

    it "reaches the same verdict from a String and from a file" do
      documents = sound_documents.values +
                  malformed_documents.values.map(&:first) +
                  [%(<svg xmlns="#{svg_ns}"/><g/>), %(<漢 xmlns="#{svg_ns}"/>),
                   large_sound_document]

      documents.each do |source|
        expect(triples(scan_file(source.b))).to eq(triples(scan(source.b))), "for #{source[0, 40].inspect}"
      end
    end

    it "leaves inspect and the advertised capabilities untouched" do
      malformed = %(<svg xmlns="#{svg_ns}" width="7"/><g/>)

      expect(scan(malformed.b)).not_to be_empty
      expect(Claricle.const_get(:Handlers).const_get(:Svg).capabilities).to eq(%i[inspect conform convert])
      expect(inspect_svg(malformed)).to have_attributes(parse_status: "ok", width: 7.0)
    end

    # `const_get` walks straight past `private_constant` -- so the Module
    # clause is what stops this passing with the feature deleted, and the
    # `::` form is what actually asserts the privacy.
    it "stays off the public surface" do
      svg = Claricle.const_get(:Handlers).const_get(:Svg)

      expect(svg.const_get(:Structure, false)).to be_a(Module)
      expect(svg.constants(false)).not_to include(:Structure)
      expect { svg::Structure }.to raise_error(NameError, /private constant/)
    end

    # Both rules `REXML::Text.check` enforces, and it runs only when the
    # DOM builds Text nodes, so this route skips both. A method rather
    # than a group-level table because `svg_ns` is a `let`.
    def unchecked_by_this_route
      {
        "a NUL in text" => %(<svg xmlns="#{svg_ns}">a#{0.chr}b</svg>),
        "a surrogate reference" => %(<svg xmlns="#{svg_ns}">&#xD800;</svg>),
        "a bare & in text" => %(<svg xmlns="#{svg_ns}">Tom & Jerry</svg>),
        "a bare & in an attribute" => %(<svg xmlns="#{svg_ns}" id="Tom & Jerry"/>),
        "a raw < in an attribute" => %(<svg xmlns="#{svg_ns}" id="a<b"/>)
      }
    end

    # The documented gap against full well-formedness, pinned in both
    # directions so the comment item 03 will quote cannot rot.
    #
    # The `&` and `<` rows are the ones that matter: they are XML 1.0
    # 2.4 markup-delimiter violations, NOT Char-production violations --
    # both characters are legal XML Chars -- so a corpus of Char cases
    # alone cannot tell "the Char production is unchecked" from
    # "Text.check never runs", which is how the comment came to describe
    # only half the gap.
    it "calls sound the shapes REXML's DOM rejects, in both rule families" do
      unchecked_by_this_route.each do |label, source|
        expect { REXML::Document.new(source) }.to raise_error(StandardError), "for #{label}"
        expect(scan(source.b)).to eq([]), "for #{label}"
      end
    end

    # The THIRD family the class comment names, unrelated to `Text.check`:
    # a CDATA section at top level AFTER the root is the one false
    # NEGATIVE in this group -- `count_roots` sees a :cdata event and
    # ignores it, so this scans clean where xmllint calls it "Extra
    # content at the end of the document". The other two rows are the
    # comment's contrast cases, both ALREADY caught, so this example
    # proves the gap is exactly as narrow as the comment claims rather
    # than a stand-in for "anything after the root is missed."
    it "misses a CDATA section after the root but catches its neighbours" do
      expect(scan(%(<svg xmlns="#{svg_ns}"/><![CDATA[x]]>).b)).to eq([])
      expect(pairs(scan(%(<svg xmlns="#{svg_ns}"/>text).b)))
        .to eq([["error", "svg.not_well_formed"]])
      expect(pairs(scan(%(<![CDATA[x]]><svg xmlns="#{svg_ns}"/>).b)))
        .to eq([["error", "svg.not_well_formed"]])
    end

    # The neighbouring limit is a DIFFERENT case and this proves it: the
    # DOM ACCEPTS an undefined general entity, so that limit records a
    # place the DOM agrees with us rather than one it catches and we
    # miss. Without this the two limits read as one.
    it "agrees with the DOM on an undefined entity, unlike the shapes above" do
      source = %(<svg xmlns="#{svg_ns}">&nope;</svg>)

      expect { REXML::Document.new(source) }.not_to raise_error
      expect(scan(source.b)).to eq([])
    end

    # FIXED, was a known false positive. These four characters are legal
    # in an XML name and REXML's OWN published grammar accepts them, but
    # REXML's live parser (a bare `REXML::Parsers::BaseParser`, still
    # what `drain` below uses) used to refuse all four. `scan` no longer
    # takes that route: `count_roots` parses through
    # `Detector.canonical_source`, which widens matching to REXML's
    # published NCNAME_STR/NAME/NMTOKEN, so these four names read clean.
    #
    # The four are checked against REXML's own NCNAME_STR rather than a
    # copy of it, so this goes red if the grammar moves under us. The
    # divergence it canaries is now two names wide: measured on rexml
    # 3.4.7, the live parser reads `a·` and `à` clean and still refuses
    # `a‿` and `a⁀`, where 3.4.4 refused all four. Each row pins the side
    # `drain` is measured on, so a release that widens or narrows the
    # divergence says so here instead of passing on a stale claim.
    it "reports no well-formedness error on four names XML actually allows" do
      anchored_ncname = /\A#{REXML::XMLTokens::NCNAME_STR}\z/

      {
        "U+00B7 middle dot" => ["·", false],
        "U+0300 combining grave" => ["̀", false],
        "U+203F undertie" => ["‿", true],
        "U+2040 character tie" => ["⁀", true]
      }.each do |label, (char, live_parser_refuses)|
        name = "a#{char}"
        source = %(<#{name}:svg xmlns:#{name}="#{svg_ns}"/>).b

        expect(name).to match(anchored_ncname), "for #{label}"
        if live_parser_refuses
          expect { drain(source) }
            .to raise_error(REXML::ParseException), "for #{label}"
        else
          expect { drain(source) }.not_to raise_error, "for #{label}"
        end

        # Reachable, not exotic: detection still calls this an SVG, so a
        # real file takes this route. U+0300 arrives by itself -- NFD is
        # the macOS filesystem default.
        expect(Claricle.detect(source)).to eq(:svg), "for #{label}"
        expect(scan(source)).to eq([]), "for #{label}"
      end
    end

    # The other side of the same divergence, and it is what makes the
    # example above a statement about FOUR characters rather than about
    # non-ASCII names in general. Without these rows, a scan that
    # refused every extended name would pass the canary.
    it "accepts the extended names REXML's parser does handle" do
      {
        "U+00C0 A-grave" => "À",
        "U+0660 arabic-indic zero" => "٠",
        "U+3005 iteration mark" => "々",
        "ASCII" => "b"
      }.each do |label, char|
        name = "a#{char}"
        source = %(<#{name}:svg xmlns:#{name}="#{svg_ns}"/>).b

        expect(Claricle.detect(source)).to eq(:svg), "for #{label}"
        expect(scan(source)).to eq([]), "for #{label}"
      end
    end

    # FIXED: `tagged(source)` -- where the caller's own reader runs --
    # used to sit inside `scan`'s rescue, so a reader bug landed on the
    # document as `svg.encoding_unusable`. It now runs before the
    # rescued region, so this propagates uncaught.
    it "propagates a reader's own ArgumentError instead of reporting it as a bad SVG" do
      broken_reader = Class.new do
        def read(*)
          raise ArgumentError, "storage backend exploded"
        end
      end.new

      expect { scan(broken_reader) }.to raise_error(ArgumentError, "storage backend exploded")
    end

    # FIXED: `tagged` used to call `source.read`/`source.dup` with no
    # limit, so RSS tracked input size 1:1 on an attacker-controlled
    # document. It now refuses past MAX_SCAN_BYTES rather than reading
    # further.
    it "refuses to scan a source past the byte cap instead of reading it unbounded" do
      max = scanner.const_get(:MAX_SCAN_BYTES)
      oversized = "<svg>#{"x" * max}</svg>"

      expect(oversized.bytesize).to be > max
      expect(pairs(scan(oversized.b))).to eq([["error", "svg.too_large_to_scan"]])
    end

    it "still scans a source exactly at the byte cap" do
      max = scanner.const_get(:MAX_SCAN_BYTES)
      padding = max - "<svg></svg>".bytesize
      at_cap = "<svg>#{" " * padding}</svg>"

      expect(at_cap.bytesize).to eq(max)
      expect(scan(at_cap.b)).to eq([])
    end

    # A String source takes the `byteslice` arm of `tagged`; only an
    # object responding to `:read` (a File, a StringIO) takes the
    # `source.read(MAX_SCAN_BYTES + 1)` arm above. Both arms carry their
    # own cap independently, so the String-only spec above never
    # exercises this one -- line-deletion-check.sh caught it: deleting
    # the `MAX_SCAN_BYTES + 1` argument off `source.read` left every
    # existing example green.
    it "refuses to scan an IO-shaped source past the byte cap instead of reading it unbounded" do
      max = scanner.const_get(:MAX_SCAN_BYTES)
      oversized = "<svg>#{"x" * max}</svg>"

      expect(pairs(scan(StringIO.new(oversized.b)))).to eq([["error", "svg.too_large_to_scan"]])
    end
  end
end
