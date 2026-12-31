# frozen_string_literal: true

require "spec_helper"

RSpec.describe "shfill paint extents" do # rubocop:disable RSpec/DescribeClass
  def render_shading(type, coords, extra = "", prefix = "")
    Claricle::Postsvg::Renderer.call_with_ledger(Eikogram::Ps::Source.parse(<<~PS))
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 400 400
      1 0 0 setrgbcolor newpath 0 0 moveto 400 0 lineto 400 400 lineto 0 400 lineto closepath fill
      #{prefix}
      << /ShadingType #{type} /ColorSpace /DeviceRGB /Coords [#{coords}] #{extra}
         /Function << /FunctionType 2 /C0 [1 1 0] /C1 [0 0 0] /N 1 >> >> shfill
    PS
  end

  {
    "" => [50, 150],
    "/Extend [false false]" => [50, 150],
    "/Extend [true false]" => [0, 150],
    "/Extend [false true]" => [50, 400],
  }.each do |extend, (left, right)|
    it "bounds an axial shading with #{extend.empty? ? 'default Extend' : extend}" do
      svg, ledger = render_shading(2, "50 0 150 0", extend)

      expect(svg).to include(%(<clipPath id="clip1"><path d="M #{left} 0 L #{right} 0 L #{right} 400 L #{left} 400 Z" /></clipPath>))
      expect(svg).to include(%(<g clip-path="url(#clip1)">\n<path d="M 0 0 L 400 0 L 400 400 L 0 400 Z" fill="url(#grad1)" />))
      expect(svg).to include('fill="#ff0000"')
      expect(ledger.entries).to be_empty
    end
  end

  it "clips an oblique axial shading at planes perpendicular to its axis" do
    svg, = render_shading(2, "0 0 200 30")
    clip = svg[/<clipPath[^>]*><path d="([^"]+)"/, 1]

    expect(clip).not_to be_nil
    points = clip.scan(/[-\d.]+/).map(&:to_f).each_slice(2).to_a
    expect(points.map { |x, y| (200 * x) + (30 * y) }).to all(be_between(-0.001, 40_900.001))
    expect(points.map(&:last).minmax).to eq([0, 400])
  end

  it "limits a default radial shading to its disc so earlier paint stays visible" do
    svg, ledger = render_shading(3, "250 40 0 250 40 30")

    expect(svg).to include('<clipPath id="clip1"><path d="M 280 40 A 30 30 0 1 1 220 40 A 30 30 0 1 1 280 40 Z" /></clipPath>')
    expect(svg).to include(%(<g clip-path="url(#clip1)">\n<path d="M 0 0 L 400 0 L 400 400 L 0 400 Z" fill="url(#grad1)" />))
    expect(svg).to include('fill="#ff0000"')
    expect(ledger.entries).to be_empty
  end

  it "reports the radial shading approximation when the first circle is outside the last" do
    svg, ledger = render_shading(3, "20 50 5 70 50 30")

    expect(svg).to include('fill="url(#grad1)"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "shfill", kind: :approximated,
                      detail: a_string_starting_with("unsupported radial shading geometry")),
    )
  end

  it "excludes the initial circle of a radial shading when the start is not extended" do
    svg, = render_shading(3, "250 40 10 250 40 30", "/Extend [false true]")

    expect(svg).to include('<clipPath id="clip1"><path d="M 0 0 L 400 0 L 400 400 L 0 400 Z M 260 40 A 10 10 0 1 0 240 40 A 10 10 0 1 0 260 40 Z" /></clipPath>')
    expect(svg).to include('<g clip-path="url(#clip1)">')
  end

  it "clips a radial shading with two nonzero circles to an annulus by default" do
    svg, ledger = render_shading(3, "250 40 10 250 40 30")

    expect(svg).to include('<clipPath id="clip1"><path d="M 280 40 A 30 30 0 1 1 220 40 A 30 30 0 1 1 280 40 Z M 260 40 A 10 10 0 1 0 240 40 A 10 10 0 1 0 260 40 Z" /></clipPath>')
    expect(ledger.entries).to be_empty
  end

  it "includes the initial radial circle only when its start is extended" do
    svg, ledger = render_shading(3, "250 40 10 250 40 30", "/Extend [true false]")

    expect(svg).to include('<clipPath id="clip1"><path d="M 280 40 A 30 30 0 1 1 220 40 A 30 30 0 1 1 280 40 Z" /></clipPath>')
    expect(ledger.entries).to be_empty
  end

  it "combines the shading extent with the BBox, current clip and transform" do
    svg, = render_shading(3, "250 40 0 250 40 30", "/BBox [240 20 270 60]",
                         "newpath 0 0 moveto 300 0 lineto 300 100 lineto closepath clip 10 20 translate")

    expect(svg).to include(<<~SVG)
      <g clip-path="url(#clip1)">
      <g transform="matrix(1 0 0 1 10.0 20.0)">
      <g clip-path="url(#clip2)">
      <path d="M 240 20 L 270 20 L 270 60 L 240 60 Z" fill="url(#grad1)" />
      </g>
      </g>
      </g>
    SVG
    expect(svg).not_to match(/<path [^>]*clip-path="url\(#clip1\)"/)
  end

  it "leaves an empty clip when the axial band lies outside the viewport" do
    svg, ledger = render_shading(2, "450 0 500 0")

    expect(svg).to include('<clipPath id="clip1"><path d="" /></clipPath>', '<g clip-path="url(#clip1)">')
    expect(ledger.entries).to be_empty
  end

  it "keeps an inner radial hole under a reflection" do
    svg, = render_shading(3, "-250 40 10 -250 40 30", "/Extend [false true]", "-1 1 scale")

    expect(svg).to include('<clipPath id="clip1"><path d="M 0 400 L -400 400 L -400 0 L 0 0 Z M -240 40 A 10 10 0 1 0 -260 40 A 10 10 0 1 0 -240 40 Z" /></clipPath>')
  end

  it "bounds both shadings in example_full so its earlier shapes remain visible" do
    fixture = File.expand_path("../../../fixtures/ps2svg/example_full.ps", __dir__)
    source = File.binread(fixture).force_encoding("UTF-8").scrub
    svg, ledger = Claricle::Postsvg::Renderer.call_with_ledger(Eikogram::Ps::Source.parse(source))

    expect(svg.scan(/<g clip-path="url\(#clip\d+\)">\n<path[^>]+fill="url\(#grad\d+\)"/).length).to eq(2)
    expect(svg).to include('d="M 280 40 A 30 30 0 1 1 220 40 A 30 30 0 1 1 280 40 Z"')
    expect(svg.split("<g clip-path=").first.scan(/<(?:path|text)[^>]+fill=/).length).to eq(12)
    expect(ledger.entries.map(&:detail)).not_to include(a_string_including("padding past"))
  end
end
