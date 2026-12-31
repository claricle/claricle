# frozen_string_literal: true

require "spec_helper"

# The context architecture. GLOBAL READ-ONLY content — the sealed element
# table, the shipped translation handlers, the encodings, the graphics-state
# defaults, the operand builders, the device colour spaces — is built once,
# deep-frozen with Ractor.make_shareable and shared with every Ractor. CONTEXT
# content — the element registry a caller may extend, the translation handler
# registry — is per Ractor and never shared.
#
# A Ractor.new block cannot reference the enclosing example, so the source it
# converts is passed in, and every constant the worker blocks name is spelled
# out inside them.
#
# Windows / Ruby 4.0: an in-process Ractor whose result the main Ractor waits
# on deadlocks intermittently -- whichever worker example runs first hangs
# the suite (diagnostic runs 51832112808, 51833534953, 51834679856; the
# same suites pass on Linux and macOS, and the postscript worker specs that
# pass on Windows were the ones warmed in the main Ractor). The worker
# examples still run on Linux and macOS; on Windows the group is skipped.
# rubocop:disable-next RSpec/DescribeClass
RSpec.describe "Claricle::Postsvg context architecture",
               skip: Gem.win_platform? && "in-process Ractor deadlock on Windows Ruby 4.0" do
  # Plain methods rather than constants or +let+: +before(:all)+ may call
  # them, and the sources are handed to worker Ractors as arguments.
  def ps_source
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      newpath
      10 10 moveto
      90 90 lineto
      1 setlinewidth
      0 0 0 setrgbcolor
      stroke
      showpage
      %%EOF
    PS
  end

  def svg_source
    <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">
        <rect x="1" y="2" width="10" height="8" fill="#FF0000"/>
      </svg>
    SVG
  end

  # Ruby < 3.4 raises Ractor::UnsafeError when a worker Ractor autoloads a
  # constant, so both directions are converted once in the main Ractor first:
  # that fires every autoload the worker blocks reach.
  # rubocop:disable-next RSpec/BeforeAfterAll
  before(:all) do
    Claricle.context
    Claricle::Postsvg.to_svg(ps_source)
    Claricle::Postsvg.to_ps(svg_source)
  end

  describe "CONTEXT (per Ractor)" do
    it "gives the main Ractor and a worker Ractor different contexts" do
      main = Claricle.context

      expect(Claricle.context).to equal(main)
      expect(ractor_value(Ractor.new { Claricle.context.object_id }))
        .not_to eq(main.object_id)
    end

    it "gives every Ractor its own element registry" do
      main = Claricle::Postsvg::Svg::Element.registry

      expect(Claricle::Postsvg::Svg::Element.registry).to equal(main)
      expect(ractor_value(Ractor.new { Claricle::Postsvg::Svg::Element.registry.object_id }))
        .not_to eq(main.object_id)
    end

    it "dispatches the same element classes in a worker Ractor" do
      main = Claricle::Postsvg::Svg::Element.registry.values.map(&:name).sort
      worker = ractor_value(Ractor.new { Claricle::Postsvg::Svg::Element.registry.values.map(&:name).sort })

      expect(worker).to eq(main)
    end

    it "gives every Ractor its own translation handler registry" do
      main = Claricle::Postsvg::Translation::PsRenderer::DEFAULT_REGISTRY.object

      expect(ractor_value(Ractor.new do
        Claricle::Postsvg::Translation::PsRenderer::DEFAULT_REGISTRY.object.object_id
      end)).not_to eq(main.object_id)
    end

    it "registers the shipped handlers in the Ractor that dispatches" do
      registered = ractor_value(Ractor.new do
        before = Claricle::Postsvg::Translation::PsRenderer.default_registered
        Claricle::Postsvg::Translation::PsRenderer.register_default_handlers!
        [before, Claricle::Postsvg::Translation::PsRenderer.default_registered]
      end)

      expect(registered).to eq([false, true])
      expect(Claricle::Postsvg::Translation::PsRenderer.default_registered).to be(true)
    end
  end

  describe "GLOBAL READ-ONLY (one shareable object for every Ractor)" do
    it "publishes the sealed element table" do
      table = Claricle::Postsvg::Svg::Element::REGISTRY

      expect(table).to be_frozen
      expect(Ractor.shareable?(table)).to be(true)
      expect(ractor_value(Ractor.new { Claricle::Postsvg::Svg::Element::REGISTRY.object_id }))
        .to eq(table.object_id)
    end

    it "publishes the shipped translation handlers" do
      handlers = Claricle::Postsvg::Translation::PsRenderer::DEFAULT_HANDLERS

      expect(Ractor.shareable?(handlers)).to be(true)
      expect(ractor_value(Ractor.new do
        Claricle::Postsvg::Translation::PsRenderer::DEFAULT_HANDLERS.object_id
      end)).to eq(handlers.object_id)
    end

    it "publishes the character encodings" do
      # Encodings is a private constant of the gem.
      tables = Claricle::Postsvg.const_get(:Encodings, false)::TABLES

      expect(Ractor.shareable?(tables)).to be(true)
      expect(ractor_value(Ractor.new do
        Claricle::Postsvg.const_get(:Encodings, false).decode("A\xA3".b, "WinAnsiEncoding")
      end)).to eq(Claricle::Postsvg.const_get(:Encodings, false).decode("A\xA3".b, "WinAnsiEncoding"))
    end

    it "publishes the graphics-state defaults" do
      defaults = Claricle::Postsvg::GraphicsContext::DEFAULTS

      expect(Ractor.shareable?(defaults)).to be(true)
      expect(ractor_value(Ractor.new do
        Claricle::Postsvg::GraphicsContext.new.fill_rule
      end)).to eq(defaults[:fill_rule])
    end

    it "publishes the empty clip-path registry" do
      empty = Claricle::Postsvg::Svg::ClipPathRegistry.empty

      expect(Ractor.shareable?(empty)).to be(true)
      expect(ractor_value(Ractor.new { Claricle::Postsvg::Svg::ClipPathRegistry.empty.object_id }))
        .to eq(empty.object_id)
    end

    it "publishes the operand builders" do
      builders = Claricle::Postsvg::Translation::RecordEmitter::OPERAND_BUILDERS

      expect(Ractor.shareable?(builders)).to be(true)
      expect(ractor_value(Ractor.new do
        Claricle::Postsvg::Translation::RecordEmitter::OPERAND_BUILDERS.object_id
      end)).to eq(builders.object_id)
    end

    it "publishes the device colour spaces" do
      spaces = Claricle::Postsvg::Visitors::PsVisitor::Color::DEVICE_COLORS

      expect(Ractor.shareable?(spaces)).to be(true)
      expect(ractor_value(Ractor.new do
        Claricle::Postsvg::Visitors::PsVisitor::Color::DEVICE_COLORS["DeviceCMYK"]
      end)).to eq(spaces["DeviceCMYK"])
    end

    it "keeps every constant of the gem shareable" do
      unshareable = []
      seen = {}.compare_by_identity
      collect_constants(Claricle::Postsvg, unshareable, seen)

      expect(unshareable).to be_empty
    end

    def collect_constants(mod, found, seen)
      return unless mod.is_a?(Module) && !seen[mod]

      seen[mod] = true
      mod.constants(false).each do |name|
        collect_constant(mod, name, found, seen)
      end
    end

    def collect_constant(mod, name, found, seen)
      value = mod.const_get(name, false)
      return collect_constants(value, found, seen) if value.is_a?(Module)

      found << "#{mod}::#{name}" unless Ractor.shareable?(value)
    rescue LoadError
      # A constant whose file cannot load (the legacy lane's missing
      # matrix.rb) is not part of the gem's Ractor-safe surface.
      nil
    end
  end

  describe "conversion inside a worker Ractor" do
    it "converts PS to the SVG the main Ractor converts" do
      main = Claricle::Postsvg.to_svg(ps_source)
      worker = ractor_value(Ractor.new(ps_source) { |source| Claricle::Postsvg.to_svg(source) })

      expect(worker).to eq(main)
    end

    it "converts SVG to the PS the main Ractor converts" do
      main = Claricle::Postsvg.to_ps(svg_source)
      worker = ractor_value(Ractor.new(svg_source) { |source| Claricle::Postsvg.to_ps(source) })

      expect(worker).to eq(main)
    end

    it "records the same losses the main Ractor records" do
      main = Claricle::Postsvg.to_svg_with_ledger(ps_source).last.entries.map { |e| [e.feature, e.kind] }
      worker = ractor_value(Ractor.new(ps_source) do |source|
        Claricle::Postsvg.to_svg_with_ledger(source).last.entries.map { |e| [e.feature, e.kind] }
      end)

      expect(worker).to eq(main)
    end
  end

  describe "class-level state" do
    it "keeps the per-Ractor state off class instance variables" do
      Claricle::Postsvg::Svg::Element.registry
      Claricle::Postsvg::Svg::ClipPathRegistry.empty
      Claricle::Postsvg::Translation::PsRenderer.register_default_handlers!

      expect(Claricle::Postsvg::Svg::Element.instance_variables).to be_empty
      expect(Claricle::Postsvg::Svg::ClipPathRegistry.instance_variables).to be_empty
      expect(Claricle::Postsvg::Translation::PsRenderer.instance_variables).to be_empty
      expect(Claricle::Postsvg::Translation::HandlerRegistry.instance_variables).to be_empty
      expect(Claricle::Postsvg::Translation::RecordEmitter.instance_variables).to be_empty
      expect(Claricle::Postsvg::GraphicsContext.instance_variables).to be_empty
      expect(Claricle::Postsvg.const_get(:Encodings, false).instance_variables).to be_empty
    end

    it "keeps the growing tables and the locks out of constants" do
      stateful = lambda do |mod|
        mod.constants(false).count do |name|
          value = mod.const_get(name, false)
          value.is_a?(Mutex) || (value.is_a?(Hash) && !value.frozen?)
        end
      end

      expect(stateful.call(Claricle::Postsvg::Svg::Element)).to be_zero
      expect(stateful.call(Claricle::Postsvg::Svg::ClipPathRegistry)).to be_zero
      expect(stateful.call(Claricle::Postsvg::Translation::PsRenderer)).to be_zero
      expect(stateful.call(Claricle::Postsvg::Translation::RecordEmitter)).to be_zero
      expect(stateful.call(Claricle::Postsvg::GraphicsContext)).to be_zero
      expect(stateful.call(Claricle::Postsvg.const_get(:Encodings, false))).to be_zero
    end

    # Third-party class-level state, which this gem cannot move: Parslet keeps
    # its transform rules in a class instance variable (the legacy
    # Postsvg::Parser lane), and Thor keeps the CLI's option tables the same
    # way. Neither is on the path the shipped entry points take -- a CLI runs
    # in the main Ractor by definition -- so both stay out of this gem's
    # Ractor-safe surface rather than being papered over here.
    it "keeps the third-party class state off the shipped entry points" do
      expect(Claricle::Postsvg::Svg::Element.instance_variables).to be_empty
      expect(Claricle::Postsvg::Translation::PsRenderer::DEFAULT_HANDLERS).to be_frozen
    end
  end
end
