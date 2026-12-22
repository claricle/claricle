# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Seeded PS to SVG properties" do # rubocop:disable RSpec/DescribeClass
  # Replay seed S with FUZZ_ITERATIONS=S+1 and the example's seed/mode filter.
  iterations = Integer(ENV.fetch("FUZZ_ITERATIONS", "20"), 10)
  raise ArgumentError, "FUZZ_ITERATIONS must be positive" unless iterations.positive?

  # Explicit seeds only: longer runs must expose new crashes, not auto-pend them.
  let(:parser_error_seeds) { [0, 1, 3, 4, 10, 11, 14, 15, 16, 17] }

  def render_outcome(source)
    Claricle::Postsvg.to_svg(source)
  rescue StandardError => e
    e
  end

  iterations.times do |seed|
    context "with seed=#{seed}" do
      let(:source) { Fuzz::PsProgramGenerator.new(seed).generate }

      it "generates reproducible programs and byte-equal SVG" do
        expect(Fuzz::PsProgramGenerator.new(seed).generate).to eq(source)
        first_svg = Claricle::Postsvg.to_svg(source)
        expect(Claricle::Postsvg.to_svg(source)).to eq(first_svg)
      end

      it "renders valid programs as well-formed SVG that leptris parses" do
        svg = Claricle::Postsvg.to_svg(source)
        document = Leptris::XML.parse(svg)
        expect(document.errors).to be_empty
        expect(document.root.name).to eq("svg")
        expect(document.root.namespace.href).to eq("http://www.w3.org/2000/svg")
      end

      %i[truncate corrupt].each do |mutation|
        it "raises only Claricle::Postsvg::Error subclasses or renders deterministically (#{mutation})" do
          if mutation == :corrupt && parser_error_seeds.include?(seed)
            pending("seed=#{seed}, corrupt: Postscript parser errors do not inherit Claricle::Postsvg::Error")
          elsif mutation == :corrupt && seed == 9
            pending("seed=9, corrupt: painting a degenerate transform raises ArgumentError: non-finite number: NaN")
          end

          mutated = Fuzz::PsProgramGenerator.new(seed).generate(mutation: mutation)
          expect(mutated).not_to eq(source)
          expect(Fuzz::PsProgramGenerator.new(seed).generate(mutation: mutation)).to eq(mutated)
          result = render_outcome(mutated)

          if result.is_a?(Exception)
            # Referencing Claricle::Postsvg::Error itself currently autoloads conflicting
            # legacy aliases and raises TypeError (superclass mismatch).
            expect(result.class.ancestors.map(&:name)).to include("Claricle::Postsvg::Error"),
                                                         "seed=#{seed}, #{mutation}: #{result.class}: #{result.message}"
          else
            expect(Claricle::Postsvg.to_svg(mutated)).to eq(result)
          end
        end
      end
    end
  end
end
