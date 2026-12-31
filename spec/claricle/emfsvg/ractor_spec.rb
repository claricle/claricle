# frozen_string_literal: true

require "spec_helper"

# The context architecture. GLOBAL READ-ONLY content — the sealed element
# table, the shipped translation handlers, the stock-object and colour tables,
# the native engine's search paths — is built once, deep-frozen with
# Ractor.make_shareable and shared with every Ractor. CONTEXT content — the
# native engine probe, the shared paint memo, the element and handler
# registries a caller may extend — is per Ractor and never shared.
#
# A Ractor.new block cannot reference the enclosing example, so every constant
# the worker blocks name is spelled out inside them.
RSpec.describe "Claricle::Emfsvg context architecture" do
  # A plain method, not a constant or +let+: +before(:all)+ may call it, and
  # the source is handed to worker Ractors as an argument.
  def source_svg
    <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">
        <rect x="1" y="2" width="10" height="8" fill="#FF0000" stroke="#00FF00"/>
        <text x="2" y="18">hi</text>
      </svg>
    SVG
  end

  # Ruby < 3.4 raises Ractor::UnsafeError when a worker Ractor autoloads a
  # constant, so both directions are converted once in the main Ractor first:
  # that fires every autoload the worker blocks reach.
  before(:all) do
    Claricle::Emfsvg.context
    emf = Claricle::Emfsvg.from_svg(source_svg)
    Claricle::Emfsvg.from_bytes(emf)
    Claricle::Emfsvg::Native.available?
    Claricle::Emfsvg::Runtime.engine
    Claricle::Emfsvg::Runtime::EngineUnavailableError
  end

  # The attribute reader Stylable parses from, standing in for a leptris node.
  def style_node(attrs)
    Struct.new(:attrs) do
      def [](name) = attrs[name]
    end.new(attrs)
  end

  # A shape's presentation values, as the plain data a Ractor can answer.
  def style_of(shape)
    [shape.fill.style, shape.fill.color.red, shape.fill.color.green,
     shape.stroke.width, shape.clip_path]
  end

  describe "CONTEXT (per Ractor)" do
    it "gives the main Ractor and a worker Ractor different contexts" do
      main = Claricle::Emfsvg.context

      expect(Claricle::Emfsvg.context).to equal(main)
      expect(ractor_value(Ractor.new { Claricle::Emfsvg.context.object_id }))
        .not_to eq(main.object_id)
    end

    it "keeps the paint memo of one Ractor to itself" do
      main = Claricle::Emfsvg::Svg::Elements::Stylable.paints("#010203", nil, nil, nil, nil, nil).first
      worker = ractor_value(Ractor.new do
        Claricle::Emfsvg::Svg::Elements::Stylable.paints("#010203", nil, nil, nil, nil, nil).first.object_id
      end)

      expect(worker).not_to eq(main.object_id)
    end

    it "still shares one paint pair inside a Ractor" do
      fill = Claricle::Emfsvg::Svg::Elements::Stylable.paints("#010204", nil, nil, nil, nil, nil).first
      again = Claricle::Emfsvg::Svg::Elements::Stylable.paints("#010204", nil, nil, nil, nil, nil).first

      expect(again).to equal(fill)
    end

    it "gives every Ractor its own element registry" do
      main = Claricle::Emfsvg::Svg::Element.registry

      expect(Claricle::Emfsvg::Svg::Element.registry).to equal(main)
      expect(ractor_value(Ractor.new { Claricle::Emfsvg::Svg::Element.registry.object_id }))
        .not_to eq(main.object_id)
    end

    it "dispatches the same element classes in a worker Ractor" do
      main = Claricle::Emfsvg::Svg::Element.registry.values.map(&:name).sort
      worker = ractor_value(Ractor.new { Claricle::Emfsvg::Svg::Element.registry.values.map(&:name).sort })

      expect(worker).to eq(main)
    end

    it "gives every Ractor its own translation handler registry" do
      main = Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_REGISTRY.object

      expect(ractor_value(Ractor.new do
        Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_REGISTRY.object.object_id
      end)).not_to eq(main.object_id)
    end
  end

  describe "GLOBAL READ-ONLY (one shareable object for every Ractor)" do
    it "publishes the sealed element table" do
      table = Claricle::Emfsvg::Svg::Element::BUILTIN_REGISTRY

      expect(table).to be_frozen
      expect(Ractor.shareable?(table)).to be(true)
      expect(ractor_value(Ractor.new { Claricle::Emfsvg::Svg::Element::BUILTIN_REGISTRY.object_id }))
        .to eq(table.object_id)
    end

    it "publishes the shipped translation handlers" do
      handlers = Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_HANDLERS

      expect(Ractor.shareable?(handlers)).to be(true)
      expect(ractor_value(Ractor.new do
        Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_HANDLERS.object_id
      end)).to eq(handlers.object_id)
    end

    it "publishes the native engine search paths" do
      paths = Claricle::Emfsvg::Native::SEARCH_DIRS

      expect(Ractor.shareable?(paths)).to be(true)
      expect(ractor_value(Ractor.new { Claricle::Emfsvg::Native::SEARCH_DIRS.size })).to eq(paths.size)
    end

    it "keeps the native engine probe main-Ractor-only: a worker answers false" do
      probe = Claricle::Emfsvg::Native.available?

      expect(ractor_value(Ractor.new { Claricle::Emfsvg::Native.available? })).to be(false)
      expect(probe).to eq(!Claricle::Emfsvg::Native.library_path.nil?)
    end

    it "keeps every constant of the gem shareable" do
      unshareable = []
      seen = {}.compare_by_identity
      collect_constants(Claricle::Emfsvg, unshareable, seen)

      expect(unshareable).to be_empty
    end

    # The suites' own support namespaces live under spec/support, not in the
    # gem, and are loaded into Claricle::Emfsvg by spec_helper.
    def spec_only?(mod)
      mod.name.to_s.match?(/::(SpecSupport|ResourceCalibration)\z/)
    end

    def collect_constants(mod, found, seen)
      return unless mod.is_a?(Module) && !seen[mod]
      return if spec_only?(mod)

      seen[mod] = true
      mod.constants(false).each do |name|
        collect_constant(mod, name, found, seen)
      end
    end

    def collect_constant(mod, name, found, seen)
      value = mod.const_get(name, false)
      return collect_constants(value, found, seen) if value.is_a?(Module)

      found << "#{mod}::#{name}" unless Ractor.shareable?(value)
    end
  end

  describe "work inside a worker Ractor" do
    # The SVG lane is this gem's own: leptris parses, the sealed table
    # dispatches, the per-Ractor memo shares paints. The EMF lane is not --
    # eikogram-emf keeps its own class-level state (bindata's argument
    # processors, the FastFill table), so a worker Ractor cannot parse or
    # serialize EMF with it. That boundary belongs to eikogram-emf, not here.
    it "parses the same SVG document the main Ractor parses" do
      main = Claricle::Emfsvg::Svg::Parser.call(source_svg).root_element
      worker = ractor_value(Ractor.new(source_svg) do |source|
        root = Claricle::Emfsvg::Svg::Parser.call(source).root_element
        [root.class.name, root.children.map { |child| [child.class.name, child.element_name] }]
      end)

      expect(worker).to eq([main.class.name,
                            main.children.map { |child| [child.class.name, child.element_name] }])
    end

    it "parses the same presentation attributes the main Ractor parses" do
      rect = Claricle::Emfsvg::Svg::Parser.call(source_svg).root_element.children.first
      main = style_of(rect)
      worker = ractor_value(Ractor.new(source_svg) do |source|
        root = Claricle::Emfsvg::Svg::Parser.call(source).root_element
        shape = root.children.first
        [shape.fill.style, shape.fill.color.red, shape.fill.color.green,
         shape.stroke.width, shape.clip_path]
      end)

      expect(worker).to eq(main)
    end

    it "builds a step from the shared table in a worker Ractor" do
      arity = ractor_value(Ractor.new do
        Claricle::Emfsvg::RuntimeSteps.build({ "name" => "render" }).arity
      end)

      expect(arity).to eq(1)
    end

    it "runs the Ruby lane in a worker Ractor in auto mode" do
      expect(ractor_value(Ractor.new { Claricle::Emfsvg::Runtime.engine })).to eq(:ruby)
    end

    it "names the main-Ractor boundary when a worker demands the native engine" do
      previous = ENV.fetch(Claricle::Emfsvg::Runtime::ENV_KEY, nil)
      ENV[Claricle::Emfsvg::Runtime::ENV_KEY] = "native"
      begin
        message = ractor_value(Ractor.new do
          Claricle::Emfsvg::Runtime.from_bytes("\0".b)
          "rendered"
        rescue Claricle::Emfsvg::Runtime::EngineUnavailableError => e
          e.message
        end)
      ensure
        ENV[Claricle::Emfsvg::Runtime::ENV_KEY] = previous
      end

      expect(message).to include("main Ractor")
    end
  end

  describe "class-level state" do
    it "keeps the per-Ractor state off class instance variables" do
      Claricle::Emfsvg::Native.available?
      Claricle::Emfsvg::Svg::Element.registry
      Claricle::Emfsvg::Svg::Elements::Stylable.parse_style(style_node("fill" => "#010203"))

      expect(Claricle::Emfsvg::Svg::Element.instance_variables).to be_empty
      expect(Claricle::Emfsvg::Svg::Elements::Stylable.instance_variables).to be_empty
      expect(Claricle::Emfsvg::Native.instance_variables).to be_empty
      expect(Claricle::Emfsvg::Translation::EmfRenderer.instance_variables).to be_empty
      expect(Claricle::Emfsvg::Translation::HandlerRegistry.instance_variables).to be_empty
    end

    it "keeps the growing tables and the locks out of constants" do
      stateful = lambda do |mod|
        mod.constants(false).count do |name|
          value = mod.const_get(name, false)
          value.is_a?(Mutex) || (value.is_a?(Hash) && !value.frozen?)
        end
      end

      expect(stateful.call(Claricle::Emfsvg::Svg::Element)).to be_zero
      expect(stateful.call(Claricle::Emfsvg::Svg::Elements::Stylable)).to be_zero
      expect(stateful.call(Claricle::Emfsvg::Native)).to be_zero
      expect(stateful.call(Claricle::Emfsvg::Translation::EmfRenderer)).to be_zero
      expect(stateful.call(Claricle::Emfsvg::Visitors::EmrVisitor)).to be_zero
    end
  end
end
