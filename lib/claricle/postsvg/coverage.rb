# frozen_string_literal: true

require "yaml"

module Claricle
  module Postsvg
    # Measured conversion surface: which PostScript operators the PS -> SVG
    # visitor handles, which DSC comments the renderer reads, and which SVG
    # elements the SVG -> PS translation has a handler for.
    #
    # The surface report comes from the live registries. The corpus report
    # counts the mappings exercised during conversion in both directions.
    class Coverage
      # Keywords that visit_unknown routes to a dedicated visitor method.
      UNKNOWN_ROUTES = {
        "where" => :visit_where,
        "languagelevel" => :visit_languagelevel,
        "array" => :visit_new_array,
      }.freeze

      # DSC comments Renderer#compute_viewbox reads from the program header.
      DSC_COMMENTS = ["%%BoundingBox", "%%HiResBoundingBox"].freeze

      CORPUS_GLOB = "{ps2svg/**/*.{ps,eps},round_trip/**/*.svg}"

      # Actual visits and emissions, grouped by fixture and direction.
      def self.corpus_report(root: File.expand_path("../../../spec/fixtures", __dir__))
        Corpus.new(root).report
      end

      class Corpus
        CATEGORIES = {
          "ps_to_svg" => %w[dsc_comments ps_operators svg_elements unknown_operators],
          "svg_to_ps" => %w[ps_operators svg_elements],
        }.freeze

        def initialize(root)
          @root = root
          @totals = CATEGORIES.transform_values do |categories|
            categories.to_h { |category| [category, Hash.new(0)] }
          end
        end

        def report
          paths = Dir.glob(CORPUS_GLOB, base: @root).sort
          fixtures = paths.to_h { |path| [path, convert(path)] }
          { "fixtures" => fixtures, "totals" => @totals.transform_values { |counts| sorted(counts) } }
        end

        private

        def convert(path)
          source = File.read(File.join(@root, path))
          direction = path.end_with?(".svg") ? "svg_to_ps" : "ps_to_svg"
          counts = direction == "svg_to_ps" ? reverse(source) : forward(source)
          counts.each do |category, hits|
            totals = @totals.fetch(direction).fetch(category)
            hits.each { |name, count| totals[name] += count }
          end
          { "direction" => direction, "status" => "ok" }.merge(sorted(counts))
        rescue Claricle::Postsvg::Error => e
          { "status" => "error", "class" => e.class.name, "message" => e.message }
        end

        def sorted(counts)
          counts.transform_values { |hits| hits.sort.to_h }
        end

        def forward(source)
          program = Source.parse(source)
          renderer = Renderer.new(program, Options.new)
          operators = Hash.new(0)
          unknown = Hash.new(0)
          elements = Hash.new(0)
          renderer.visitor.operator_counts = operators
          renderer.visitor.unknown_counts = unknown
          renderer.builder.element_counts = elements
          renderer.call
          { "dsc_comments" => viewbox_comments(program.header),
            "ps_operators" => operators, "svg_elements" => elements,
            "unknown_operators" => unknown }
        end

        # Match Renderer#compute_viewbox: at most one box supplies the viewport.
        def viewbox_comments(header)
          return { "%%HiResBoundingBox" => 1 } if header.hires_bounding_box
          return { "%%BoundingBox" => 1 } if header.bounding_box

          {}
        end

        def reverse(source)
          document = Svg::Parser.call(source)
          registry = Translation::PsRenderer.default_registry
          renderer = Translation::PsRenderer.new(document, eps: false, registry: registry)
          elements = Hash.new(0)
          program = renderer.call(element_counts: elements)
          # The serializer adds showpage when absent from the program body.
          tokens = Source::Lexer.tokenize(Serializer.call(program))
          operators = tokens.filter_map { |token| token.value if token.type == :operator }
          { "ps_operators" => operators.tally, "svg_elements" => elements }
        end
      end
      private_constant :Corpus

      def initialize(visitor_class: Visitors::PsVisitor,
                     registry: Translation::PsRenderer.default_registry)
        @visitor_class = visitor_class
        @registry = registry
      end

      def to_h
        {
          "dsc_comments" => { "read" => DSC_COMMENTS.sort, "total" => DSC_COMMENTS.size },
          "ps_operators" => category("keywords", ps_operators),
          "svg_elements" => category("tags", svg_elements),
        }
      end

      def to_yaml
        YAML.dump(to_h)
      end

      # Keyword -> handling visitor method name, or nil when unhandled.
      def ps_operators
        Model::Operators.load_all!
        routes = Model::Operators.keywords.to_h do |keyword|
          [keyword, :"visit_#{Model::Operators[keyword].allocate.visit_name}"]
        end
        routes.merge!(UNKNOWN_ROUTES.except(*routes.keys))
        routes.transform_values! { |name| handled_by(name) }

        # Font keywords depend on runtime context and can fall through to
        # the unhandled-operator ledger entry.
        font_keywords = Encodings::TABLES.keys + ["definefont"]
        font_keywords.to_h { |name| [name, nil] }.merge(routes)
      end

      # SVG tag -> handler class name, or nil when no handler is registered.
      def svg_elements
        Svg::Elements.load_all!
        Svg::Element.registry.transform_values do |element_class|
          @registry.handler_for(element_class.allocate)&.name
        end
      end

      private

      def handled_by(method_name)
        method_name.to_s if @visitor_class.public_method_defined?(method_name)
      end

      def category(key, entries)
        sorted = entries.sort.to_h
        {
          "handled" => sorted.values.compact.size,
          "total" => sorted.size,
          key => sorted,
        }
      end
    end
  end
end
