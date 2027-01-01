# frozen_string_literal: true

require "spec_helper"
require "claricle/emfsvg/visitors"

# The Context architecture (CONTEXT-ARCHITECTURE.md): every piece of
# module- and class-level state in this gem is one of exactly two things.
#
# GLOBAL READ-ONLY is built once -- at require, or seeded on first use in the
# main Ractor -- then deep-frozen with Ractor.make_shareable and shared with
# every Ractor; a later write is a bug. CONTEXT is per Ractor and lives in a
# Claricle::Context slot.
#
# A worker Ractor that touches anything else raises Ractor::IsolationError,
# which is what these examples pin from both sides. Ruby 4 in CI; the Ractor
# API prints an experimental warning, which is expected.
RSpec.describe "the Context architecture" do
  # Ruby < 3.4 raises Ractor::UnsafeError when a worker Ractor autoloads a
  # constant ("require by autoload on non-main Ractor is not supported"), so
  # every constant the worker blocks name is loaded in the main Ractor first.
  before(:all) do
    source = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" width="10" height="10" viewBox="0 0 10 10">
        <rect x="1" y="1" width="4" height="4" fill="#123456"/>
      </svg>
    SVG
    Claricle.context
    Claricle::Postsvg::Svg::Parser.call(source)
    program, = Claricle::Postsvg::Translation::PsRenderer.call_with_ledger(
      Claricle::Postsvg::Svg::Parser.call(source)
    )
    program.body.map(&:class)
    Claricle::Emfsvg::Svg::Parser.call(source)
    Claricle::Emfsvg::Svg::Elements::Stylable.paints("#123456", nil, nil, nil, nil, nil)
    Claricle::Postsvg::Translation::PsRenderer.register_default_handlers!
    Claricle::Emfsvg::BsdRand.new
    Claricle.detect(File.binread(File.expand_path("../fixtures/detector/valid.png", __dir__)))
    # Ruby < 3.4 cannot autoload OR require inside a worker Ractor, so the
    # lazily loaded constants and delegates the hub API reaches are loaded
    # here too: the transform parsers, the render stack, the PNG reader and
    # the SVG conformance profiles.
    [
      Claricle::Postsvg::Svg::PathData::Parser,
      Claricle::Postsvg::Svg::PathData::Command,
      Claricle::Emfsvg::Svg::PathData::Parser,
      Claricle::Emfsvg::Svg::PathData::Command,
      Claricle::Emfsvg::Svg::TransformParser,
      Eikogram::Emf::Model::Geometry::Matrix,
      Eikogram::Emf::Backend,
      Eikogram::Emf::Detector,
      Eikogram::Emf::Native
    ].map(&:name)
    Claricle.const_get(:ConversionEngine, false).load!
    require "eikopixel-png"
    require "eikogram/svg/conform"
    # Exercise the hub API once in the main Ractor so the delegates' and
    # lutaml's own lazy autoloads are resolved before any worker runs.
    image = Claricle::Image.from_content(source, format: :svg)
    image.inspection
    image.conformance_report
    image.convert(to: :ps)
  end

  # `Handlers` is a private constant; registry_spec reaches it the same way.
  handlers = Claricle.const_get(:Handlers)
  svg_handler = handlers.const_get(:Svg)

  # Ractor blocks see neither described_class nor example locals, so every
  # constant inside one is spelled out.
  def context_in_worker
    ractor_value(Ractor.new { Claricle.context.object_id })
  end

  # The PostScript record classes one SVG source translates to, in
  # Postsvg::Svg::Parser -> PsRenderer order.
  def record_classes(source)
    document = Claricle::Postsvg::Svg::Parser.call(source)
    program, = Claricle::Postsvg::Translation::PsRenderer.call_with_ledger(document)
    program.body.map(&:class)
  end

  # The element classes one SVG source parses to, in document order.
  def record_tree(source)
    Claricle::Emfsvg::Svg::Parser.call(source).root_element.children.map(&:class)
  end

  describe Claricle::Context do
    it "gives the calling Ractor one Context" do
      expect(Claricle.context).to equal(Claricle.context)
      expect(described_class.current).to equal(Claricle.context)
    end

    it "gives a worker Ractor a Context of its own" do
      expect(context_in_worker).not_to eq(Claricle.context.object_id)
    end

    it "keeps a slot in the Ractor that filled it" do
      Claricle.context.store(:context_spec_probe, :main)

      probed = ractor_value(Ractor.new { Claricle.context.key?(:context_spec_probe) })
      expect(probed).to be(false)
      expect(Claricle.context[:context_spec_probe]).to eq(:main)
    end

    it "builds a slot's value once per Ractor" do
      Claricle.context.delete(:context_spec_probe)

      first = Claricle.context.fetch(:context_spec_probe) { [].freeze }
      expect(Claricle.context[:context_spec_probe]).to equal(first)
    end
  end

  describe "global read-only state" do
    it "shares one sealed SVG element table per transformer" do
      expect(Ractor.shareable?(Claricle::Emfsvg::Svg::Element::BUILTIN_REGISTRY)).to be(true)
      expect(Ractor.shareable?(Claricle::Postsvg::Svg::Element::REGISTRY)).to be(true)
    end

    it "seals the element tables with every shipped element in them" do
      expect(Claricle::Emfsvg::Svg::Element::BUILTIN_REGISTRY).to include("rect", "pattern")
      expect(Claricle::Postsvg::Svg::Element::REGISTRY).to include("rect", "svg")
    end

    it "shares the BSD rand sequence and the default handler tables" do
      expect(Ractor.shareable?(Claricle::Emfsvg::BsdRand::VALUES)).to be(true)
      expect(Ractor.shareable?(Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_HANDLERS)).to be(true)
      expect(Ractor.shareable?(Claricle::Postsvg::Translation::PsRenderer::DEFAULT_HANDLERS)).to be(true)
    end

    it "shares the handles standing in for the per-Ractor registries" do
      expect(Ractor.shareable?(Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_REGISTRY)).to be(true)
      expect(Ractor.shareable?(Claricle::Postsvg::Translation::PsRenderer::DEFAULT_REGISTRY)).to be(true)
    end

    it "shares the tables the transformers read as they work" do
      expect(Ractor.shareable?(Claricle::Postsvg::Svg::ClipPathRegistry.empty)).to be(true)
      expect(Ractor.shareable?(Claricle::Postsvg::GraphicsContext::DEFAULTS)).to be(true)
      expect(Ractor.shareable?(Claricle::Postsvg::Translation::RecordEmitter::OPERAND_BUILDERS)).to be(true)
      expect(Ractor.shareable?(Claricle::Emfsvg::Svg::Color::NAMED_COLORS)).to be(true)
      expect(Ractor.shareable?(Claricle::Emfsvg::Visitors::EmrVisitor::HATCH_PATTERNS)).to be(true)
    end

    it "shares the CGM interpreter's silent element table with a worker Ractor" do
      silent = Claricle::Cgmpdf.const_get(:Interpreter)::SILENT
      expect(Ractor.shareable?(silent)).to be(true)

      identifiers = ractor_value(Ractor.new { Claricle::Cgmpdf.const_get(:Interpreter)::SILENT.fetch(2) })
      expect(identifiers).to equal(silent.fetch(2))
    end

    it "shares the CGM frame's default VDC extents with a worker Ractor" do
      extents = Claricle::Cgmpdf.const_get(:Frame)::DEFAULT_EXTENTS
      expect(Ractor.shareable?(extents)).to be(true)

      corners = ractor_value(Ractor.new { Claricle::Cgmpdf.const_get(:Frame)::DEFAULT_EXTENTS.fetch(:integer) })
      expect(corners).to equal(extents.fetch(:integer))
    end

    it "shares the handler declarations the hub's own registry is built from" do
      expect(Ractor.shareable?(svg_handler.supported_formats)).to be(true)
      expect(Ractor.shareable?(svg_handler.convert_targets)).to be(true)
      expect(Ractor.shareable?(svg_handler.supported_profiles)).to be(true)
    end

    it "reads the hub's declarations from a worker Ractor" do
      declarations = ractor_value(Ractor.new do
        Claricle.const_get(:Handlers).const_get(:Svg).convert_targets
      end)

      expect(declarations).to eq(%i[eps ps emf])
    end

    it "keeps a runtime registration out of the sealed table" do
      element = Claricle::Postsvg::Svg::OpenElement

      Claricle::Postsvg::Svg::Element.register("contextSpec", element)

      expect(Claricle::Postsvg::Svg::Element.registry["contextSpec"]).to equal(element)
      expect(Claricle::Postsvg::Svg::Element::REGISTRY).not_to have_key("contextSpec")
    ensure
      Claricle::Postsvg::Svg::Element.registry.delete("contextSpec")
    end

    it "binds the core readers per call, so no UnboundMethod is kept at class level" do
      # The earlier CLASS_OF-style constants were unshareable -- Ruby 3.3
      # cannot make an UnboundMethod shareable at all -- and a worker
      # Ractor raised Ractor::IsolationError on Claricle::Image::KIND_OF
      # before any Image.from_content path was reached
      # (claricle/claricle#155). The private Claricle::CoreCall takes the
      # reader from the core class on each call instead.
      worker = ractor_value(Ractor.new do
        [
          Claricle.const_get(:CoreCall, false).call(Object, :class, 1),
          Claricle.const_get(:CoreCall, false).call(Object, :is_a?, "s", String),
          Claricle.const_get(:CoreCall, false).call(Hash, :size, { a: 1 }),
          Claricle.const_get(:Fault, false).message(RuntimeError.new("x" * 3))
        ]
      end)

      expect(worker).to eq([Integer, true, 1, "xxx"])
    end

    it "shares the classifier, handler and step-builder tables" do
      lossiness = Claricle.const_get(:Lossiness, false)
      handlers = Claricle.const_get(:Handlers, false)
      tables = [
        lossiness.const_get(:RULES, false),
        lossiness.const_get(:VALUE_RULES, false),
        lossiness.const_get(:SOLID_COLOUR, false),
        lossiness.const_get(:ATTR_ALLOWED_PREFIXED, false),
        handlers.const_get(:PdfArlington, false).const_get(:Kind, false).const_get(:ACCEPTS, false),
        handlers.const_get(:DscKeywords, false).const_get(:OTHER_PART, false),
        handlers.const_get(:DscKeywords, false).const_get(:PARTIAL_OTHER_PART, false),
        handlers.const_get(:Pdf, false).const_get(:MESSAGES, false),
        Claricle::Emfsvg::Svg::Stroke.const_get(:COSMETIC_DASH_PATTERNS, false),
        Claricle::Emfsvg::RuntimeSteps.const_get(:STEPS, false)
      ]

      tables.each do |table|
        expect(table).to be_frozen
        expect(Ractor.shareable?(table)).to be(true)
      end
    end

    it "answers a handler's empty converter table without building one" do
      handler = handlers.const_get(:Svg)

      expect(handler.convert_sources).to eq([])
      expect(Ractor.shareable?(handler.converters)).to be(true)
    end
  end

  describe "context state" do
    it "keeps the BSD rand cursor to each generator instance" do
      first = Claricle::Emfsvg::BsdRand.new
      second = Claricle::Emfsvg::BsdRand.new
      first_two = first.values.first(2)

      expect(first.next).to eq(first_two.first)
      expect(second.next).to eq(first_two.first)
      expect(first.next).to eq(first_two.last)
    end

    it "keeps the paint cache per Ractor" do
      paints = Claricle::Emfsvg::Svg::Elements::Stylable.paints("#123456", nil, nil, nil, nil, nil)
      expect(Claricle::Emfsvg::Svg::Elements::Stylable.paints("#123456", nil, nil, nil, nil, nil))
        .to equal(paints)

      built_in_worker = ractor_value(Ractor.new do
        Claricle::Emfsvg::Svg::Elements::Stylable.paints("#123456", nil, nil, nil, nil, nil).first.object_id
      end)

      expect(built_in_worker).not_to eq(paints.first.object_id)
    end

    it "builds the default handler registry per Ractor" do
      Claricle::Postsvg::Translation::PsRenderer.register_default_handlers!

      expect(Claricle::Postsvg::Translation::PsRenderer.default_registered).to be(true)
      registered = ractor_value(Ractor.new { Claricle::Postsvg::Translation::PsRenderer.default_registered })
      expect(registered).to be(false)
    end
  end

  describe "a conversion inside a worker Ractor" do
    # Numeric colours only: a colour keyword resolves through
    # Eikogram::Ps::Color::NAMED_COLORS, a mutable constant in the
    # eikogram-ps gem, and a worker Ractor raises
    # Ractor::IsolationError there before any claricle-owned state is
    # reached. Writing the program out is blocked the same way, by a Proc the
    # eikogram-ps serializer defines in the main Ractor. Both are
    # reported upstream; what runs here is everything this gem owns -- the
    # parse, the element table, the paint cache, the handler registry and the
    # whole SVG -> PostScript translation.
    let(:source) do
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="10" height="10" viewBox="0 0 10 10">
          <rect x="1" y="1" width="4" height="4" fill="#123456"/>
          <g transform="translate(1,2)"><circle cx="5" cy="5" r="2" fill="#654321"/></g>
          <path d="M1 8 L8 8" stroke="#000000" stroke-width="0.5" fill="none"/>
        </svg>
      SVG
    end

    it "translates SVG to the PostScript records the main Ractor gets" do
      svg_source = source

      translated = ractor_value(Ractor.new(svg_source) do |document_source|
        document = Claricle::Postsvg::Svg::Parser.call(document_source)
        program, = Claricle::Postsvg::Translation::PsRenderer.call_with_ledger(document)
        program.body.map(&:class)
      end)

      expect(translated).not_to be_empty
      expect(translated).to eq(record_classes(svg_source))
    end

    it "translates SVG to the element tree the main Ractor gets" do
      svg_source = source

      tree = ractor_value(Ractor.new(svg_source) do |document_source|
        Claricle::Emfsvg::Svg::Parser.call(document_source).root_element.children.map(&:class)
      end)

      expect(tree).to eq(record_tree(svg_source))
    end

    it "detects a format" do
      png = File.binread(File.expand_path("../fixtures/detector/valid.png", __dir__))

      expect(ractor_value(Ractor.new(png) { |bytes| Claricle.detect(bytes) })).to eq(:png)
    end
  end

  describe "the hub API inside a worker Ractor" do
    # Ruby-lane paths only: the native hub opens in the main Ractor (Fiddle
    # is Ractor-unsafe), so a worker lists no hub-only format and a
    # hub-only pair answers UnsupportedFormat exactly as on a machine
    # without the library.
    let(:svg_path) { File.expand_path("../fixtures/conform/valid.svg", __dir__) }
    let(:svg) { File.binread(svg_path) }
    let(:png) { File.binread(File.expand_path("../fixtures/conform/valid.png", __dir__)) }
    let(:eps) { File.binread(File.expand_path("../fixtures/inspect/basic.eps", __dir__)) }
    let(:jpeg) { File.binread(File.expand_path("../fixtures/codecs/one_pixel.jpg", __dir__)) }

    def inspect_in_worker(bytes, format)
      ractor_value(Ractor.new(bytes, format) do |content, source_format|
        Claricle::Image.from_content(content, format: source_format).inspection
      end)
    end

    it "gives a worker Ractor no native hub, whatever the main Ractor found" do
      main = [Claricle::Native.available?, Claricle::Native.library_path]
      worker = ractor_value(Ractor.new do
        [Claricle::Native.available?, Claricle::Native.library]
      end)

      expect(worker).to eq([false, nil])
      expect(main.last.nil?).to eq(!main.first)
    end

    it "lists the Ruby handlers' formats and no hub-only format" do
      formats = ractor_value(Ractor.new { Claricle.formats })

      expect(formats).to eq(%i[cgm emf eps pdf png ps svg wmf])
      expect(formats).not_to include(:dib, :qr, :jpeg, :webp, :tiff, :gif, :bmp, :avif, :jxl, :heic)
      expect(Claricle.formats).to include(:svg, :pdf)
    end

    it "answers UnsupportedFormat for a hub-only pair, as without the library" do
      outcome = ractor_value(Ractor.new(png) do |bytes|
        Claricle::Image.from_content(bytes, format: :png).convert(to: :dib)
        "converted"
      rescue Claricle::UnsupportedFormat => e
        e.message
      end)

      expect(outcome).to include("not supported for convert to :dib")
    end

    it "answers UnsupportedFormat for a raster codec pair in a worker Ractor" do
      outcome = ractor_value(Ractor.new(jpeg) do |bytes|
        Claricle::Image.from_content(bytes, format: :jpeg).convert(to: :png)
        "converted"
      rescue Claricle::UnsupportedFormat => e
        e.message
      end)

      expect(outcome).to eq("format :jpeg is not supported for convert to :png")
    end

    it "inspects an SVG, a PNG and an EPS as the main Ractor does" do
      %i[svg png eps].each do |format|
        bytes = { svg: svg, png: png, eps: eps }.fetch(format)
        main = Claricle::Image.from_content(bytes, format: format).inspection
        worker = inspect_in_worker(bytes, format)

        expect(worker.format).to eq(main.format)
        expect(worker.parse_status).to eq(main.parse_status)
        expect(worker.issues.map(&:code)).to eq(main.issues.map(&:code))
      end
    end

    it "conforms an SVG: the report and the path predicate" do
      valid = ractor_value(Ractor.new(svg) do |bytes|
        Claricle::Image.from_content(bytes, format: :svg).conformance_report.valid
      end)
      predicate = ractor_value(Ractor.new(svg_path) { |path| Claricle.conform?(path) })

      expect(valid).to eq(:yes)
      expect(predicate).to be(true)
    end

    it "converts SVG to PostScript and EPS to SVG as the main Ractor does" do
      [[:svg, svg, :ps], [:eps, eps, :svg]].each do |format, bytes, target|
        main = Claricle::Image.from_content(bytes, format: format).convert(to: target).content
        worker = ractor_value(Ractor.new(bytes, format, target) do |content, source_format, to|
          Claricle::Image.from_content(content, format: source_format).convert(to: to).content
        end)

        expect(worker.bytesize).to eq(main.bytesize)
        expect(worker).to start_with(main[0, 12])
      end
    end

    it "routes an inbound conversion past a handler with no converters" do
      # The empty converter table is read, never built, in a worker: before
      # the audit `converters` was `@converters ||= {}`, which raised
      # Ractor::IsolationError on the first inbound route lookup.
      sources = ractor_value(Ractor.new do
        Claricle.const_get(:Handlers).const_get(:Svg).convert_sources
      end)

      expect(sources).to eq([])
    end

    it "documents the third-party boundaries: PNG decoding and the EMF parse in a worker" do
      # eikopixel-png decodes through BinData, which memoizes a class ivar
      # on first parse, and eikogram-emf selects its native backend through
      # Gem::Platform.local / Fiddle — both outside this gem. Everything
      # claricle owns runs in the worker; these two paths are the delegates'.
      png_outcome = ractor_value(Ractor.new(png) do |bytes|
        Claricle::Image.from_content(bytes, format: :png).conformance_report.valid
        "reported"
      rescue StandardError => e
        e.message
      end)
      emf = File.binread(File.expand_path("../fixtures/image1.emf", __dir__))
      emf_outcome = ractor_value(Ractor.new(emf) do |bytes|
        Claricle::Image.from_content(bytes, format: :emf).inspection.format
        "inspected"
      rescue StandardError => e
        e.message
      end)

      # Before eikopixel-png 0.2.2 the PNG path reached BinData, which
      # memoizes its arg processor in a class ivar on first parse. Since
      # 0.2.2 ValidationOrchestrator#validate refuses in a worker Ractor by
      # design — the report model is a lutaml model — and names #analyze as
      # the worker-safe entry point. Either way the boundary is the
      # delegate's, not claricle's.
      expect(png_outcome).to match(%r{
        instance\ variables\ of\ classes/modules|
        cannot\ construct\ a\ model\ in\ a\ worker\ Ractor
      }x)
      # eikogram-emf 0.2.4 parses inside a worker Ractor (eikogram-emf-ruby
      # #185). Before that, on Ruby 3.4+ the probe reached
      # Gem::Platform.local (a memoized class ivar) inside eikogram-emf;
      # before 3.4 the delegate's own autoload or Proc-defined reader
      # raised first.
      expect(emf_outcome).to match(%r{
        \Ainspected\Z|
        instance\ variables\ of\ classes/modules|require\ by\ autoload\ on\ non-main\ Ractor|
        defined\ with\ an\ un-shareable\ Proc
      }x)
    end
  end
end
