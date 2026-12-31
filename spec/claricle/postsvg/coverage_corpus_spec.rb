# frozen_string_literal: true

require "spec_helper"
require "yaml"

RSpec.describe Claricle::Postsvg::Coverage do
  let(:report) { described_class.corpus_report }
  let(:fixtures) { report.fetch("fixtures") }

  it "matches the pinned report for the conversion corpus" do
    expect(report).to eq(YAML.safe_load_file(fixture_path("coverage/corpus.yml")))
  end

  it "produces byte-identical YAML on successive runs" do
    first = YAML.dump(report)
    expect(YAML.dump(described_class.corpus_report).b).to eq(first.b)
  end

  it "covers the ledger fixtures in path order with the same typed errors" do
    ledger = YAML.safe_load_file(fixture_path("ledger/corpus.yml"))
    expect(fixtures.keys).to eq(ledger.keys.sort)
    expect(fixtures.select { |_, entry| entry["status"] == "error" })
      .to eq(ledger.select { |_, entry| entry["status"] == "error" })
  end

  it "counts each execution of a procedure body and each emitted shape" do
    entry = fixtures.fetch("ps2svg/new_tests/02_transforms.ps")
    expect(entry["ps_operators"]).to include("DrawSquare" => 3, "lineto" => 9, "fill" => 3)
    expect(entry["svg_elements"]).to eq("svg" => 1, "g" => 4, "path" => 3, "text" => 1)
  end

  it "counts a fallback once in dispatches and once in the unknown subset" do
    entry = fixtures.fetch("ps2svg/new_tests/12_full_feature_test.ps")
    expect(entry["ps_operators"]["rectfill"]).to eq(1)
    expect(entry["unknown_operators"]["rectfill"]).to eq(1)
  end

  it "counts the viewport comment and elements inside emitted definitions" do
    entry = fixtures.fetch("ps2svg/example_full.ps")
    expect(entry["dsc_comments"]).to eq("%%BoundingBox" => 1)
    expect(entry["svg_elements"]).to include("defs" => 1, "clipPath" => 2, "stop" => 4)
  end

  it "keeps canonical SVG bytes when counting is enabled" do
    path = "ps2svg/new_tests/12_full_feature_test.ps"
    program = Eikogram::Ps::Source.parse(read_fixture(path))
    renderer = Claricle::Postsvg::Renderer.new(program, Claricle::Postsvg::Options.new)
    renderer.visitor.operator_counts = Hash.new(0)
    renderer.visitor.unknown_counts = Hash.new(0)
    renderer.builder.element_counts = Hash.new(0)

    golden = fixture_path("canonical_svg/#{path.sub(/\.ps\z/, '.svg.golden')}")
    expect(renderer.call.b).to eq(File.binread(golden))
  end

  it "counts nested translation visits and the serializer's final showpage" do
    entry = fixtures.fetch("round_trip/transform/nested_groups.svg")
    expect(entry["svg_elements"]).to eq(
      "Claricle::Postsvg::Svg::Elements::Svg" => 1,
      "Claricle::Postsvg::Svg::Elements::Group" => 2,
      "Claricle::Postsvg::Svg::Elements::Rect" => 1,
    )
    expect(entry["ps_operators"]).to include("concat" => 2, "rlineto" => 3, "showpage" => 1)
  end

  it "excludes unvisited descendants of defs" do
    entry = fixtures.fetch("round_trip/gradient/linear.svg")
    expect(entry["svg_elements"].keys).to contain_exactly(
      "Claricle::Postsvg::Svg::Elements::Svg",
      "Claricle::Postsvg::Svg::Elements::Defs",
      "Claricle::Postsvg::Svg::Elements::Rect",
    )
  end

  it "sums successful fixtures by direction and sorts the counters" do
    report.fetch("totals").each do |direction, totals|
      entries = fixtures.values.select { |entry| entry["direction"] == direction }
      totals.each do |category, hits|
        expected = entries.flat_map { |entry| entry.fetch(category).to_a }
          .group_by(&:first).transform_values { |pairs| pairs.sum(&:last) }
        expect(hits).to eq(expected)
        expect(hits.keys).to eq(hits.keys.sort)
      end
    end
  end
end
