# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Provider text to path" do # rubocop:disable RSpec/DescribeClass
  let(:bytes) { File.binread(fixture_path("fonts/postsvg-test.ttf")) }
  let(:provider) { { "PostsvgTest" => bytes }.method(:fetch) }

  def source(body)
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      /PostsvgTest findfont 20 scalefont setfont
      10 15 moveto #{body}
    PS
  end

  def render(body, font_provider: provider, **options)
    Claricle::Postsvg.to_svg_with_ledger(source(body), text: :path, font_provider: font_provider, **options)
  end

  it "draws charpath outlines with a provider while show defaults to text" do
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(
      source("(A) false charpath fill 10 40 moveto (A) show"), font_provider: provider
    )

    expect(svg).to include("<path", "M 10 15 C 14 28.3333 18 28.3333 22 15 Z", "<text")
    expect(ledger).to be_empty
  end

  it "accepts successful outlines in strict mode and counts only unresolved glyphs" do
    options = { text: :path, font_provider: provider, strict: true }
    body = "(A) show (A) false charpath fill"
    svg = Claricle::Postsvg.to_svg(source(body), **options)
    expect(svg.scan(/<path\b/).size).to eq(2)

    mixed = source("#{body} 10 40 moveto (B) show (B) false charpath fill")
    expect { Claricle::Postsvg.to_svg(mixed, **options) }.to raise_error(Claricle::Postsvg::LossError) do |error|
      expect(error.ledger.entries.map { |entry| [entry.feature, entry.kind] })
        .to eq([["show", :approximated], ["charpath", :dropped]])
    end
  end

  ["show", "false charpath fill"].each do |operator|
    it "draws provider outlines for #{operator} under the current transform" do
      svg, ledger = render("2 3 scale (A) #{operator}")

      expect(svg).to include("<path", "C 9 18.3333 13 18.3333 17 5 Z", 'transform="scale(2 3)"')
      expect(svg).not_to include("<text")
      expect(ledger).to be_empty
    end
  end

  it "uses CFF cubics and the horizontal advance for consecutive glyphs" do
    # Give the metrics fixture's blank H a same-length Type 2 CharString
    # with hmoveto, rrcurveto and endchar, keeping all INDEX offsets.
    font = File.binread(fixture_path("fonts/postsvg-metrics.otf"))
    blank = [28, 0, 254, 139, 189, 19, 128, 139, 22, 14].pack("C*")
    font[blank] = [139, 22, 139, 239, 239, 139, 139, 39, 8, 14].pack("C*")
    svg, ledger = render("(HH) show", font_provider: ->(_) { font })

    expect(svg).to include("C 10 17 12 17 12 15 Z", "C 25 17 27 17 27 15 Z")
    expect(ledger).to be_empty
  end

  it "decodes charpath bytes with the selected encoding before positioning glyphs" do
    svg, ledger = render(<<~PS)
      /PostsvgTest findfont dup length dict begin
        { 1 index /FID ne {def} {pop pop} ifelse } forall
        /Encoding ISOLatin1Encoding def
      currentdict end /Latin exch definefont pop
      /Latin findfont 20 scalefont setfont <A041> false charpath fill
    PS

    expect(svg).to include("C 19 28.3333 23 28.3333 27 15 Z")
    expect(ledger).to be_empty
  end

  it "uses a mapped file when the provider has no face" do
    svg, ledger = render("(A) show", font_provider: {}.method(:[]),
                                     fonts: { "PostsvgTest" => fixture_path("fonts/postsvg-test.ttf") })
    expect(svg).to include("C 14 28.3333 18 28.3333 22 15 Z")
    expect(ledger).to be_empty
  end

  it "reports only the real losses when the provider cannot resolve the face" do
    svg, ledger = render("(A) show (A) false charpath fill", font_provider: {}.method(:[]))

    expect(svg).to include("<text")
    expect(ledger.entries.map { |entry| [entry.feature, entry.kind] })
      .to eq([["show", :approximated], ["charpath", :dropped]])
  end
end
