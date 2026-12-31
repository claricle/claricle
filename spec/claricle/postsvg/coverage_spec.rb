# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::Coverage do
  # Regenerate with: bundle exec rake coverage:surface
  let(:pinned) { File.binread(File.expand_path("../../fixtures/coverage/surface.yml", __dir__)) }

  it "matches the pinned surface report" do
    expect(described_class.new.to_yaml.b).to eq(pinned)
  end

  it "pins makepattern to the shading visitor that handles it" do
    operators = YAML.safe_load(pinned).fetch("ps_operators").fetch("keywords")

    expect(operators.fetch("makepattern")).to eq("visit_makepattern")
  end

  it "reports handled and total counts per category" do
    report = described_class.new.to_h

    expect(report.keys).to eq(%w[dsc_comments ps_operators svg_elements])
    %w[ps_operators svg_elements].each do |category|
      entries = report[category].values.last
      expect(report[category]["total"]).to eq(entries.size)
      expect(report[category]["handled"]).to eq(entries.values.compact.size)
    end
  end

  it "lists every registered operator keyword and the routes of visit_unknown" do
    keywords = described_class.new.ps_operators.keys

    expect(keywords).to include(*Claricle::Postsvg::Model::Operators.keywords)
    expect(keywords).to include("where", "languagelevel", "array", "definefont",
                                "StandardEncoding")
  end

  %w[rectfill rectstroke rectclip].each do |keyword|
    it "reports #{keyword} as unhandled when conversion drops it" do
      source = "0 0 0 1 setcmykcolor 0 0 10 10 #{keyword} showpage"
      _svg, ledger = Claricle::Postsvg.to_svg_with_ledger(source)

      expect(ledger.entries).to include(
        have_attributes(feature: keyword, kind: :dropped, detail: "unhandled operator"),
      )
      expect(described_class.new.ps_operators.fetch(keyword)).to be_nil
    end
  end

  it "excludes font keywords resolved by visit_unknown from the handled count" do
    keywords = described_class.new.ps_operators

    %w[ISOLatin1Encoding StandardEncoding WinAnsiEncoding definefont].each do |keyword|
      expect(keywords.fetch(keyword)).to be_nil
    end
    expect(keywords.fetch("array")).to eq("visit_new_array")
    expect(keywords.fetch("fill")).to eq("visit_fill")
  end

  it "documents that the encoding names are counted as keywords, not PLRM operators" do
    readme = File.read(File.expand_path("../../../README.adoc", __dir__))
    section = readme[/^=== Conversion surface report\n(.*?)(?=^==)/m, 1].to_s

    encodings = described_class.new.ps_operators.keys.grep(/Encoding\z/)

    expect(encodings).to contain_exactly("ISOLatin1Encoding", "StandardEncoding", "WinAnsiEncoding")
    expect(section).to include(*encodings.map { |name| "`#{name}`" })
    expect(section).to include("not PLRM operators")
  end

  it "lists the DSC comments the renderer reads" do
    expect(described_class.new.to_h["dsc_comments"])
      .to eq("read" => ["%%BoundingBox", "%%HiResBoundingBox"], "total" => 2)
  end

  it "maps registered SVG tags to their handler classes" do
    tags = described_class.new.svg_elements

    expect(tags.keys).to match_array(Claricle::Postsvg::Svg::Element.registry.keys)
    expect(tags["rect"]).to eq("Claricle::Postsvg::Translation::Handlers::RectHandler")
  end

  it "diverges from the pinned report when a visit method changes" do
    visitor = Class.new(Claricle::Postsvg::Visitors::PsVisitor) { undef_method :visit_add }
    coverage = described_class.new(visitor_class: visitor)

    expect(coverage.ps_operators["add"]).to be_nil
    expect(coverage.to_yaml).not_to eq(pinned)
  end

  it "diverges from the pinned report when an element handler changes" do
    registry = Claricle::Postsvg::Translation::HandlerRegistry.new
    registry.register(Claricle::Postsvg::Svg::Elements::Rect,
                      Claricle::Postsvg::Translation::Handlers::RectHandler)
    coverage = described_class.new(registry: registry)

    expect(coverage.svg_elements.compact)
      .to eq("rect" => "Claricle::Postsvg::Translation::Handlers::RectHandler")
    expect(coverage.to_yaml).not_to eq(pinned)
  end

  it "is deterministic across runs" do
    first = described_class.new.to_yaml
    second = described_class.new.to_yaml

    expect(second).to eq(first)
  end
end
