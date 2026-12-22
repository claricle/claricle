# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::FontMetrics do
  def source(body, size: 20)
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      /Metrics findfont #{size} scalefont setfont
      #{body}
    PS
  end

  def provider(extension)
    bytes = File.binread(fixture_path("fonts/postsvg-metrics.#{extension}")).freeze
    { "Metrics" => bytes }.method(:fetch)
  end

  def render(ps, **options)
    renderer = Claricle::Postsvg::Renderer.new(Eikogram::Postscript::Source.parse(ps), Claricle::Postsvg::Options.new(**options))
    renderer.call
    renderer
  end

  def replace_font_uint16(bytes, table, offset, value)
    count = bytes.unpack1("@4n")
    entry = count.times.find { |index| bytes.byteslice(12 + (16 * index), 4) == table }
    start = bytes.unpack1("@#{20 + (16 * entry)}N")
    bytes[start + offset, 2] = [value].pack("n")
    bytes
  end

  { "ttf" => 45, "otf" => 48 }.each do |extension, width|
    it "returns the exact #{extension} advance on two independent renders" do
      runs = Array.new(2) do
        renderer = render(source("7 (Hello) stringwidth"), font_provider: provider(extension))
        expect(renderer.ledger).to be_empty
        renderer.visitor.stack.last(3)
      end
      expect(runs).to eq([[7, width, 0], [7, width, 0]])
    end
  end

  it "uses the OpenType horizontal advance for a CFF glyph with a nominal width" do
    renderer = render(source("(H) stringwidth", size: 1000), font_provider: provider("otf"))
    expect(renderer.visitor.stack.last(2)).to eq([750, 0])
    expect(renderer.ledger).to be_empty
  end

  it "uses the mapped path font when the provider has no bytes for this face" do
    fonts = { "Metrics" => fixture_path("fonts/postsvg-metrics.ttf") }
    renderer = render(source("7 (Hello) stringwidth"), text: :path, fonts: fonts, font_provider: {}.method(:[]))
    expect(renderer.visitor.stack.last(3)).to eq([7, 45, 0])
    expect(renderer.ledger).to be_empty
  end

  it "measures a hex string with fractional scaling in path mode" do
    renderer = render(source("<48656C6C6F> stringwidth", size: 12.5), text: :path, font_provider: provider("otf"))
    expect(renderer.visitor.stack.last(2)).to eq([30, 0])
    expect(renderer.ledger).to be_empty
  end

  it "uses the re-encoded font's space slot and original face name" do
    ps = source(<<~PS)
      /Metrics findfont dup length dict begin
        { 1 index /FID ne {def} {pop pop} ifelse } forall
        /Encoding ISOLatin1Encoding def
      currentdict end /Latin exch definefont pop
      /Latin findfont 20 scalefont setfont <A0> stringwidth
    PS
    renderer = render(ps, font_provider: provider("ttf"))
    expect(renderer.visitor.stack.last(2)).to eq([5, 0])
    expect(renderer.ledger).to be_empty
  end

  it "forwards the provider through the public API without loading unused fonts" do
    ps = source("(Hello) stringwidth /Unused findfont 10 scalefont setfont")
    expect(Claricle::Postsvg.to_svg(ps, font_provider: provider("ttf"), strict: true)).to include("<svg")
  end

  it "keeps the zero advance and existing approximation without a provider" do
    renderer = render(source("(Hello) stringwidth"))
    expect(renderer.visitor.stack.last(2)).to eq([0, 0])
    expect(renderer.ledger.entries).to contain_exactly(
      have_attributes(feature: "stringwidth", kind: :approximated,
                      detail: "font metrics unavailable; using zero advance"),
    )
  end

  it "reports an unavailable face without looking for a substitute" do
    renderer = render(source("(Hello) stringwidth"), font_provider: {}.method(:[]))
    expect(renderer.visitor.stack.last(2)).to eq([0, 0])
    expect(renderer.ledger.entries).to contain_exactly(have_attributes(feature: "stringwidth", kind: :approximated))
  end

  it "reports a missing glyph instead of returning a partial advance" do
    renderer = render(source("(Hello!) stringwidth"), font_provider: provider("ttf"))
    expect(renderer.visitor.stack.last(2)).to eq([0, 0])
    expect(renderer.ledger.entries).to contain_exactly(have_attributes(feature: "stringwidth", kind: :approximated))
  end

  %w[ttf otf].each do |extension|
    {
      "truncated tables" => ->(bytes) { bytes.byteslice(0, 400) },
      "a table cut at 465 bytes" => ->(bytes) { bytes.byteslice(0, 465) },
      "a table cut at 468 bytes" => ->(bytes) { bytes.byteslice(0, 468) },
      "zero horizontal metrics" => ->(bytes) { replace_font_uint16(bytes, "hhea", 34, 0) },
      "too many horizontal metrics" => ->(bytes) { replace_font_uint16(bytes, "hhea", 34, 7) },
      "an out-of-range glyph ID" => ->(bytes) { replace_font_uint16(bytes, "maxp", 4, 2) },
    }.each do |damage, corrupt|
      it "reports unavailable metrics for #{extension} bytes with #{damage}" do
        bytes = instance_exec(File.binread(fixture_path("fonts/postsvg-metrics.#{extension}")), &corrupt)
        renderer = render(source("7 (Hello) stringwidth"), font_provider: ->(_) { bytes })

        expect(renderer.visitor.stack.last(3)).to eq([7, 0, 0])
        expect(renderer.ledger.entries).to contain_exactly(
          have_attributes(feature: "stringwidth", kind: :approximated,
                          detail: "font metrics unavailable; using zero advance"),
        )
      end
    end
  end
end
