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
    Claricle::Emfsvg::BsdRand.next
    Claricle.detect(File.binread(File.expand_path("../fixtures/detector/valid.png", __dir__)))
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
      expect(Ractor.shareable?(Claricle::Emfsvg::BsdRand.values)).to be(true)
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
  end

  describe "context state" do
    it "keeps the BSD rand cursor per Ractor" do
      Claricle::Emfsvg::BsdRand.reset
      Claricle::Emfsvg::BsdRand.next
      first_two = Claricle::Emfsvg::BsdRand.values.first(2)

      replayed = ractor_value(Ractor.new do
        Claricle::Emfsvg::BsdRand.reset
        [Claricle::Emfsvg::BsdRand.next, Claricle::Emfsvg::BsdRand.next]
      end)

      # The worker replayed the sequence from its own start; the main Ractor's
      # cursor is where this Ractor left it.
      expect(replayed).to eq(first_two)
      expect(Claricle::Emfsvg::BsdRand.next).to eq(first_two.last)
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
    # Eikogram::Postscript::Color::NAMED_COLORS, a mutable constant in the
    # eikogram-postscript gem, and a worker Ractor raises
    # Ractor::IsolationError there before any claricle-owned state is
    # reached. Writing the program out is blocked the same way, by a Proc the
    # eikogram-postscript serializer defines in the main Ractor. Both are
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
end
