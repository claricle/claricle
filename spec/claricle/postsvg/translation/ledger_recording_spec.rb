# frozen_string_literal: true

require "spec_helper"

RSpec.describe "SVG to PS loss recording" do # rubocop:disable RSpec/DescribeClass
  def render_with_ledger(source)
    Claricle::Postsvg::Translation::PsRenderer.call_with_ledger(Claricle::Postsvg::Svg::Parser.call(source))
  end

  def svg(content)
    %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">#{content}</svg>)
  end

  def losses_of(ledger)
    ledger.entries.map { |entry| [entry.feature, entry.kind] }
  end

  it "records one approximation for the linear gradient's paint" do
    source = File.read(File.expand_path("../../../fixtures/round_trip/gradient/linear.svg", __dir__))
    program, ledger = render_with_ledger(source)

    expect(ledger.to_h).to eq("entries" => [
                                { "direction" => "svg_to_ps", "feature" => "paint",
                                  "kind" => "approximated", "location" => "element 3",
                                  "detail" => "fill url(#linear-paint): using current color" },
                              ],
                              "summary" => { "dropped" => 0, "approximated" => 1 })
    expect(Claricle::Postsvg::Serializer.call(program, creator: Claricle::Postsvg::CREATOR))
      .to eq(Claricle::Postsvg.to_ps(source))
  end

  it "records a dropped element while rendering its supported children" do
    program, ledger = render_with_ledger(svg('<switch><rect width="10" height="10"/></switch>'))

    expect(losses_of(ledger)).to eq([["switch", :dropped]])
    expect(ledger.entries.first.location).to eq("element 2")
    expect(program.body).to include(an_instance_of(Eikogram::Postscript::Model::Operators::Painting::Fill))
  end

  it "records the image marker as an approximation" do
    _program, ledger = render_with_ledger(svg('<image href="image.png" width="10" height="10"/>'))

    expect(losses_of(ledger)).to eq([["image", :approximated]])
  end

  it "records the estimated text bounds as an approximation" do
    _program, ledger = render_with_ledger(svg('<text x="10" y="20">Hello</text>'))

    expect(losses_of(ledger)).to eq([["text", :approximated]])
    expect(ledger.entries.first.detail).to eq("text bounds estimated without font metrics")
  end

  it "locates a loss at the element that caused it" do
    source = svg('<g opacity="0.5"><rect width="10" height="10" rx="2"/></g>')
    _program, ledger = render_with_ledger(source)

    expect(ledger.entries.map { |entry| [entry.feature, entry.location] })
      .to eq([["opacity", "element 2"], ["rect rx/ry", "element 3"]])
  end

  it "records the attributes this translation cannot represent" do
    content = '<rect width="10" height="10" opacity="0.5" fill-opacity="0.5" ' \
              'stroke-opacity="0.5" filter="url(#f)" mask="url(#m)" ' \
              'clip-path="url(#c)" stroke="red" stroke-dasharray="4 2"/>'
    _program, ledger = render_with_ledger(svg(content))

    expect(losses_of(ledger)).to eq([["clip-path", :dropped],
                                     ["fill-opacity", :dropped],
                                     ["filter", :dropped],
                                     ["mask", :dropped],
                                     ["opacity", :dropped],
                                     ["stroke-opacity", :dropped],
                                     ["stroke-dasharray", :dropped]])
  end

  it "records no loss for an element it represents exactly" do
    _program, ledger = render_with_ledger(svg('<rect width="10" height="10" fill="#123456"/>'))

    expect(ledger).to be_empty
  end

  it "approximates the page size of a document that states none" do
    document = '<svg xmlns="http://www.w3.org/2000/svg"></svg>'
    _program, ledger = render_with_ledger(document)

    expect(losses_of(ledger)).to eq([["bounding box", :approximated]])
    expect(ledger.entries.first.location).to eq(Claricle::Postsvg::Ledger::FILE_LOCATION)
  end

  it "records no page-size loss when the document states a viewport" do
    _program, ledger = render_with_ledger(svg(""))

    expect(ledger).to be_empty
  end
end
