# frozen_string_literal: true

require "spec_helper"

# Covers the visitor, renderer and public conversion entry point together.
RSpec.describe "PS to SVG loss recording" do # rubocop:disable RSpec/DescribeClass
  let(:source) do
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      mystery (A) true charpath (B) [1 2] xyshow (C) stringwidth
    PS
  end
  let(:program) { Eikogram::Ps::Source.parse(source) }
  let(:file_scope) { { "location" => "file" } }
  let(:expected_entries) do
    [
      { "direction" => "ps_to_svg", "feature" => "mystery",
        "kind" => "dropped", "detail" => "unhandled operator" },
      { "direction" => "ps_to_svg", "feature" => "charpath",
        "kind" => "dropped", "detail" => "requires font metrics" },
      { "direction" => "ps_to_svg", "feature" => "xyshow",
        "kind" => "dropped", "detail" => "not yet implemented" },
      { "direction" => "ps_to_svg", "feature" => "stringwidth",
        "kind" => "approximated",
        "detail" => "font metrics unavailable; using zero advance" },
    ].map { |entry| entry.merge(file_scope) }
  end
  let(:expected_report) do
    { "entries" => expected_entries,
      "summary" => { "dropped" => 3, "approximated" => 1 } }
  end

  def features_of(ledger)
    ledger.entries.map { |entry| [entry.feature, entry.kind] }
  end

  it "returns ordered losses alongside the rendered SVG" do
    _svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(program)

    expect(ledger).to be_a(Claricle::Postsvg::Ledger)
    expect(ledger.to_h).to eq(expected_report)
  end

  it "preserves the exact SVG produced before loss recording was added" do
    expected_svg = <<~SVG
      <?xml version="1.0" encoding="UTF-8"?>
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
      <g transform="translate(0 100) scale(1 -1)">
      <!-- unhandled operator: mystery -->
      <!-- charpath: requires font metrics -->
      <!-- xyshow: not yet implemented -->
      </g>
      </svg>
    SVG
    svg, = Claricle::Postsvg::Renderer.call_with_ledger(program)

    expect(svg).to eq(expected_svg)
    expect(Claricle::Postsvg::Renderer.call(program)).to eq(expected_svg)
    expect(Claricle::Postsvg.to_svg(source)).to eq(expected_svg)
  end

  it "uses a caller-provided ledger and preserves zero stringwidth advance" do
    ledger = Claricle::Postsvg::Ledger.new
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(
      builder: Claricle::Postsvg::SvgBuilder.new, ledger: ledger,
    )
    visitor.visit_program(program)

    expect(visitor.ledger).to equal(ledger)
    expect(ledger.to_h).to eq(expected_report)
    expect(visitor.stack.last(2)).to eq([0, 0])
  end

  it "creates an independent default ledger for each visitor" do
    first = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    second = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    first.visit_program(program)

    expect(first.ledger.entries.size).to eq(4)
    expect(second.ledger.entries).to be_empty
  end

  it "creates independent ledgers with deterministic serialization on each render" do
    first_svg, first = Claricle::Postsvg::Renderer.call_with_ledger(program)
    second_svg, second = Claricle::Postsvg::Renderer.call_with_ledger(program)

    expect(first).not_to equal(second)
    expect(first.to_yaml).to eq(second.to_yaml)
    expect(first_svg).to eq(second_svg)
  end

  it "records only executed losses and retains repeated occurrences" do
    conditional = Eikogram::Ps::Source.parse(
      "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n" \
      "false { ignored } if 2 { mystery } repeat",
    )
    _svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(conditional)

    expect(ledger.entries.map(&:feature)).to eq(%w[mystery mystery])
  end

  it "keeps the loss entries and SVG comments for unsupported rectangle operators" do
    rectangles = <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      0 0 100 100 rectclip
      5 5 20 30 rectfill
      10 10 40 50 rectstroke
    PS
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(rectangles)

    operators = %w[rectclip rectfill rectstroke]
    expect(features_of(ledger)).to eq(operators.map { |name| [name, :dropped] })
    expect(svg.scan(/<!-- unhandled operator: (\w+) -->/).flatten).to eq(operators)
  end

  describe "color operators" do
    def color_program(body)
      Eikogram::Ps::Source.parse(
        "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n#{body} " \
        "0 0 moveto 10 0 lineto 10 10 lineto fill",
      )
    end

    it "records one approximated DeviceCMYK entry and keeps the SVG bytes" do
      svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(
        color_program("0 0 0 1 setcmykcolor"),
      )

      expect(ledger.entries.size).to eq(1)
      entry = ledger.entries.first
      expect([entry.direction, entry.feature, entry.kind])
        .to eq(["ps_to_svg", "DeviceCMYK", :approximated])
      expect(entry.detail).to include("profile-free")
      expect(svg).to include("#000000")
      expect(svg).not_to include("DeviceCMYK")
      expect(Claricle::Postsvg::Renderer.call(color_program("0 0 0 1 setcmykcolor")))
        .to eq(svg)
    end

    ["0.5 setgray", "1 0 0 setrgbcolor", "0.5 0.5 0.5 sethsbcolor"].each do |op|
      it "records no entry for #{op}" do
        _svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(
          color_program(op),
        )

        expect(ledger.entries).to be_empty
      end
    end
  end

  it "returns an empty ledger for supported drawing operations" do
    drawing = Eikogram::Ps::Source.parse("newpath 0 0 moveto 10 10 lineto stroke")
    options = Claricle::Postsvg::Options.new(page_size: [50, 60])
    svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(drawing, options)

    expect(ledger.entries).to be_empty
    expect(svg).to eq(Claricle::Postsvg::Renderer.call(drawing, options))
    expect(svg).to include('viewBox="0 0 50 60"')
  end

  it "approximates the page size when the program states no bounding box" do
    drawing = Eikogram::Ps::Source.parse("newpath 0 0 moveto 10 10 lineto stroke")

    expect(features_of(Claricle::Postsvg::Renderer.call_with_ledger(drawing)[1]))
      .to eq([["bounding box", :approximated]])
  end

  it "records no loss for a caller-configured page size" do
    drawing = Eikogram::Ps::Source.parse("newpath 0 0 moveto 10 10 lineto stroke")

    expect(Claricle::Postsvg::Renderer.call_with_ledger(drawing, Claricle::Postsvg::Options.new(page_size: [50, 60]))[1])
      .to be_empty
  end

  it "records in-place mutation as dropped" do
    mutation = Eikogram::Ps::Source.parse(
      "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n" \
      "<< /a 1 >> /a 2 put (abc) 1 (x) putinterval",
    )

    expect(features_of(Claricle::Postsvg::Renderer.call_with_ledger(mutation)[1]))
      .to eq([["put", :dropped], ["putinterval", :dropped]])
  end

  it "records every page after the first as dropped" do
    paged = Eikogram::Ps::Source.parse(
      "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n" \
      "showpage showpage showpage",
    )

    expect(features_of(Claricle::Postsvg::Renderer.call_with_ledger(paged)[1]))
      .to eq([["showpage", :dropped], ["showpage", :dropped]])
  end

  it "records an operand that stays unknown at translation time" do
    underflow = Eikogram::Ps::Source.parse(
      "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n" \
      "5 add 0 0 moveto 10 10 lineto stroke",
    )
    _svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(underflow)

    expect(ledger.entries.map { |entry| [entry.feature, entry.kind] })
      .to eq([["operand", :approximated]])
    expect(ledger.entries.first.detail)
      .to eq("operand not statically known; using 0")
  end
end
