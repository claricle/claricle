# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::Visitors::PsVisitor::Shading do # rubocop:disable RSpec/SpecFilePathFormat
  let(:fill) { "newpath 0 0 moveto 20 0 lineto 20 20 lineto closepath fill" }
  let(:axial) do
    <<~PS
      << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Extend [true true]
         /Function << /FunctionType 2 /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >>
    PS
  end
  let(:radial) do
    <<~PS
      << /ShadingType 3 /ColorSpace [/Indexed /DeviceRGB 1 <00ff00ff00ff>]
         /Coords [50 50 0 50 50 50]
         /Function << /FunctionType 2 /C0 [0] /C1 [1] /N 1 >> >>
    PS
  end

  def render(source)
    program = Eikogram::Ps::Source.parse("%!PS\n%%BoundingBox: 0 0 100 100\n#{source}")
    Claricle::Postsvg::Renderer.call_with_ledger(program)
  end

  it "uses a pattern built with the identity matrix as the fill paint" do
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(<<~PS)
      %!PS
      %%BoundingBox: 0 0 100 100
      << /PatternType 2 /Shading << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0]
         /Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >> >>
      matrix makepattern setpattern 0 0 moveto 50 0 lineto 50 50 lineto closepath fill
    PS

    expect(svg).to include('<linearGradient id="grad1"', 'fill="url(#grad1)"')
    expect(ledger.entries).to contain_exactly(have_attributes(feature: "setpattern", kind: :approximated,
                                                              detail: a_string_including("Extend false")))
  end

  it "keeps the gradient at the page origin when translated before setpattern" do
    svg, ledger = render(<<~PS)
      << /PatternType 2 /Shading #{axial} >> matrix makepattern
      50 0 translate setpattern #{fill}
    PS

    expect(svg).to include('<g transform="translate(50 0)">', 'fill="url(#grad1)"',
                           'gradientTransform="matrix(1.0 0.0 0.0 1.0 -50.0 0.0)"')
    expect(ledger.entries).to be_empty
  end

  it "shears the path while keeping the axial gradient horizontal on the page" do
    svg, ledger = render(<<~PS)
      << /PatternType 2 /Shading #{axial} >> matrix makepattern setpattern
      [1 0 1 1 0 0] concat #{fill}
    PS

    expect(svg).to include('gradientTransform="matrix(1.0 0.0 -1.0 1.0 0.0 0.0)"')
    expect(svg).to include(<<~SVG)
      <g transform="matrix(1 0 1 1 0 0)">
      <path d="M 0 0 L 20 0 L 20 20 Z" fill="url(#grad1)" />
      </g>
    SVG
    expect(ledger.entries).to be_empty
  end

  it "anchors a reused pattern to its creation CTM across fill and stroke" do
    svg, ledger = render(<<~PS)
      /Pattern setcolorspace
      gsave
        20 40 translate
        << /PatternType 2 /Shading #{axial} >> [2 0 0 1 6 0] makepattern
      grestore
      setcolor #{fill}
      2 4 scale newpath 0 0 moveto 20 0 lineto stroke
    PS

    expect(svg).to include('gradientTransform="matrix(2 0 0 1 26.0 40.0)"', 'fill="url(#grad1)"',
                           'gradientTransform="matrix(1.0 0.0 0.0 0.25 13.0 10.0)"', 'stroke="url(#grad2)"')
    expect(ledger.entries).to be_empty
  end

  it "distinguishes pattern matrices when selecting named gradients with setcolor" do
    svg, ledger = render(<<~PS)
      /Pattern setcolorspace
      << /PatternType 2 /Shading #{axial} >> matrix makepattern /first exch def
      /second << /PatternType 2 /Shading #{axial} >> [2 0 0 1 5 0] makepattern def
      first setcolor #{fill}
      second setcolor #{fill}
    PS

    expect(svg).to include('<linearGradient id="grad1"', '<linearGradient id="grad2"',
                           'gradientTransform="matrix(2 0 0 1 5 0)"', 'fill="url(#grad1)"', 'fill="url(#grad2)"')
    expect(ledger.entries).to be_empty
  end

  it "shares an axial gradient between shfill and a shading pattern" do
    source = "#{axial} shfill << /PatternType 2 /Shading #{axial} >> setpattern #{fill}"
    svg, ledger = render(source)

    expect(svg).to eq(render(source).first)
    expect(svg.scan("<linearGradient").size).to eq(1)
    expect(svg).to include('<linearGradient id="grad1"', 'offset="0" stop-color="#ff0000"',
                           'offset="1" stop-color="#0000ff"')
    expect(svg.scan('fill="url(#grad1)"').size).to eq(2)
    expect(ledger.entries).to be_empty
  end

  it "rejects a negative exponent at the zero endpoint of a type 2 function" do
    source = <<~PS
      %!PS
      %%BoundingBox: 0 0 50 50
      << /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0]
         /Function << /FunctionType 2 /Domain [0 1] /C0 [0.5] /C1 [0.5] /N -1 >> >> shfill showpage
    PS

    expect { Claricle::Postsvg.to_svg_with_ledger(source) }
      .to raise_error(Claricle::Postsvg::RenderError, /non-finite shading weight/)
  end

  it "resolves radial stops through the Indexed palette and reuses the gradient" do
    source = "#{radial} shfill " * 2
    svg, ledger = render(source)

    expect(svg).to eq(render(source).first)
    expect(svg.scan("<radialGradient").size).to eq(1)
    expect(svg).to include('<radialGradient id="grad1"', 'offset="0" stop-color="#00ff00"',
                           'offset="1" stop-color="#ff00ff"')
    expect(svg.scan('fill="url(#grad1)"').size).to eq(2)
    expect(ledger.entries).to be_empty
  end

  it "reverses the circles and stop colors when a radial shading shrinks to a point" do
    svg, ledger = render(<<~PS)
      << /ShadingType 3 /ColorSpace /DeviceRGB /Coords [50 50 50 40 45 0]
         /Extend [false true]
         /Function << /FunctionType 2 /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >> shfill
    PS

    expect(svg).to include('<radialGradient id="grad1"', 'cx="50" cy="50" r="50" fx="40" fy="45"',
                           'offset="0" stop-color="#0000ff"', 'offset="1" stop-color="#ff0000"')
    expect(svg).to include('d="M 100 50 A 50 50 0 1 1 0 50 A 50 50 0 1 1 100 50 Z"')
    expect(svg).to include(%(<g clip-path="url(#clip1)">\n<path d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad1)" />))
    expect(ledger.entries).to be_empty
  end

  it "keeps the domain and one-sided extension aligned with a shrinking radial annulus" do
    svg, ledger = render(<<~PS)
      << /ShadingType 3 /ColorSpace /DeviceGray /Coords [50 50 40 50 50 10]
         /Domain [0.25 0.75] /Extend [true false]
         /Function << /FunctionType 2 /C0 [0] /C1 [1] /N 1 >> >> shfill
    PS

    expect(svg).to include('fr="10" cx="50" cy="50" r="40"',
                           'offset="0" stop-color="#bfbfbf"', 'offset="1" stop-color="#404040"')
    expect(svg).to include('d="M 0 0 L 100 0 L 100 100 L 0 100 Z M 60 50 A 10 10 0 1 0 40 50 A 10 10 0 1 0 60 50 Z"')
    expect(ledger.entries).to be_empty
  end

  %w[clip eoclip].each do |operator|
    it "preserves the triangle for a second #{operator}, axial shfill and subsequent stroke" do
      svg, ledger = render(<<~PS)
        newpath 0 0 moveto 60 0 lineto 60 60 lineto closepath
        #{operator} #{operator} #{axial} shfill stroke
      PS

      expect(svg.scan("<clipPath").size).to eq(1)
      expect(svg).to include('<clipPath id="clip1"><path d="M 0 0 L 60 0 L 60 60 Z"')
      expect(svg).to include('fill="url(#grad1)" clip-path="url(#clip1)"',
                             'd="M 0 0 L 60 0 L 60 60 Z" fill="none" stroke="#000000"')
      expect(ledger.entries).to be_empty
    end

    it "clips an extended axial shading to an empty path after newpath #{operator} until grestore" do
      svg, ledger = render(<<~PS)
        gsave newpath #{operator} #{axial} shfill grestore
        #{axial} shfill
      PS

      expect(svg).to include('<clipPath id="clip1"><path d="" /></clipPath>')
      expect(svg).to include(<<~SVG)
        <path d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad1)" clip-path="url(#clip1)" />
        <path d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad1)" />
      SVG
      expect(ledger.entries).to be_empty
    end
  end

  it "keeps the hole in an even-odd clip with two contours of the same winding" do
    contours = <<~PS
      newpath 0 0 moveto 80 0 lineto 80 80 lineto 0 80 lineto closepath
      20 20 moveto 60 20 lineto 60 60 lineto 20 60 lineto closepath
    PS
    svg, ledger = render(<<~PS)
      gsave #{contours} clip #{axial} shfill grestore
      #{contours} eoclip #{axial} shfill
    PS

    path = "M 0 0 L 80 0 L 80 80 L 0 80 Z M 20 20 L 60 20 L 60 60 L 20 60 Z"
    expect(svg).to include(%(<clipPath id="clip1"><path d="#{path}" /></clipPath>),
                           %(<clipPath id="clip2"><path d="#{path}" clip-rule="evenodd" /></clipPath>))
    expect(svg.scan(/fill="url\(#grad1\)" clip-path="url\(#(clip\d+)\)"/).flatten).to eq(%w[clip1 clip2])
    expect(ledger.entries).to be_empty
  end

  it "intersects every active clip with the shading extent and restores the saved clip" do
    svg, ledger = render(<<~PS)
      newpath 0 0 moveto 60 0 lineto 60 100 lineto 0 100 lineto closepath clip
      gsave
      newpath 0 0 moveto 100 0 lineto 100 60 lineto 0 60 lineto closepath clip
      #{radial} shfill
      grestore
      #{axial} shfill
    PS

    expect(svg).to include(<<~SVG)
      <g clip-path="url(#clip1)">
      <g clip-path="url(#clip3)">
      <path d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad1)" clip-path="url(#clip2)" />
      </g>
      </g>
      <path d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad2)" clip-path="url(#clip1)" />
    SVG
    expect(ledger.entries).to be_empty
  end

  it "reuses the same even-odd clip definition across shading fills" do
    source = "gsave newpath 0 0 moveto 60 0 lineto 60 60 lineto closepath eoclip #{axial} shfill grestore "
    svg, ledger = render(source * 2)

    expect(svg.scan("<clipPath").size).to eq(1)
    expect(svg).to include('<clipPath id="clip1"><path d="M 0 0 L 60 0 L 60 60 Z" clip-rule="evenodd" /></clipPath>')
    expect(svg.scan('fill="url(#grad1)" clip-path="url(#clip1)"').size).to eq(2)
    expect(ledger.entries).to be_empty
  end

  it "paints the page without consuming the current path or changing its paint" do
    svg, = render(<<~PS)
      0.5 setgray newpath 5 5 moveto 10 5 lineto 10 10 lineto closepath
      #{axial} shfill fill
    PS

    expect(svg).to include('d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad1)"',
                           'd="M 5 5 L 10 5 L 10 10 Z" fill="#808080"')
  end

  it "keeps a clip fixed when the shading is translated afterwards" do
    svg, ledger = render(<<~PS)
      newpath 0 0 moveto 20 0 lineto 20 20 lineto closepath clip
      30 0 translate
      #{axial} shfill
    PS

    expect(svg).to include(<<~SVG)
      <g clip-path="url(#clip1)">
      <g transform="matrix(1 0 0 1 30.0 0.0)">
      <path d="M -30 0 L 70 0 L 70 100 L -30 100 Z" fill="url(#grad1)" />
      </g>
      </g>
    SVG
    expect(ledger.entries).to be_empty
  end

  it "intersects identical paths clipped at different translations before shfill" do
    svg, ledger = render(<<~PS)
      newpath 0 0 moveto 60 0 lineto 60 60 lineto closepath clip
      10 0 translate
      newpath 0 0 moveto 60 0 lineto 60 60 lineto closepath eoclip
      5 0 translate
      #{axial} shfill
    PS

    expect(svg).to include('<clipPath id="clip2"><path d="M 0 0 L 60 0 L 60 60 Z" clip-rule="evenodd" /></clipPath>')
    expect(svg).to include(<<~SVG)
      <g clip-path="url(#clip1)">
      <g transform="matrix(1 0 0 1 10.0 0.0)" clip-path="url(#clip2)">
      <g transform="matrix(1.0 0.0 0.0 1.0 5.0 0.0)">
      <path d="M -15 0 L 85 0 L 85 100 L -15 100 Z" fill="url(#grad1)" />
      </g>
      </g>
      </g>
    SVG
    expect(ledger.entries).to be_empty
  end

  it "preserves a scaled clip when the shading resets the matrix" do
    svg, ledger = render(<<~PS)
      [2 0 0 4 10 20] setmatrix
      newpath 0 0 moveto 20 0 lineto 20 10 lineto closepath clip
      [1 0 0 1 0 0] setmatrix
      #{axial} shfill
    PS

    expect(svg).to include(<<~SVG)
      <g transform="matrix(2 0 0 4 10 20)" clip-path="url(#clip1)">
      <g transform="matrix(0.5 0.0 0.0 0.25 -5.0 -5.0)">
      <path d="M 0 0 L 100 0 L 100 100 L 0 100 Z" fill="url(#grad1)" />
      </g>
      </g>
    SVG
    expect(ledger.entries).to be_empty
  end

  it "consumes runtime dictionaries through both unknown operator routes" do
    builder = Claricle::Postsvg::SvgBuilder.new
    builder.open_svg(viewbox: "0 0 100 100", width: 100, height: 100)
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: builder)
    shading = Eikogram::Ps::Source.parse(axial).body.first
    visitor.stack.push(42, { "PatternType" => 2, "Shading" => shading }, shading)
    %w[shfill setpattern].each do |keyword|
      Eikogram::Ps::Model::UnknownOperator.new(keyword: keyword).accept(visitor, nil)
    end
    builder.close_svg

    expect(visitor.stack).to eq([42])
    expect(visitor.graphics.current.fill_color).to eq("url(#grad1)")
    expect(builder.to_s).to include('fill="url(#grad1)"')
    expect(visitor.ledger.entries).to be_empty
  end

  [1, 4, 5, 6, 7].each do |type|
    it "drops shading type #{type} and paints its first stop" do
      svg, ledger = render(<<~PS)
        << /ShadingType #{type} /ColorSpace /DeviceRGB
           /Function << /FunctionType 2 /C0 [0 0.5 1] /C1 [1 0 0] /N 1 >> >> shfill
      PS

      expect(svg).to include('fill="#0080ff"')
      expect(ledger.entries).to contain_exactly(
        have_attributes(feature: "shfill", kind: :dropped, detail: a_string_including("shading type #{type}")),
      )
    end
  end

  it "drops a colored tiling pattern and keeps the previous flat color" do
    svg, ledger = render("0.5 setgray << /PatternType 1 /PaintType 1 >> setpattern #{fill}")

    expect(svg).to include('fill="#808080"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "setpattern", kind: :dropped, detail: a_string_including("PatternType 1")),
    )
  end

  it "uses black when a mesh has no first stop and the current paint is a gradient" do
    svg, ledger = render(<<~PS)
      << /PatternType 2 /Shading #{axial} >> setpattern
      << /ShadingType 4 /ColorSpace /DeviceRGB >> shfill
    PS

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped, detail: a_string_including("shading type 4", "black")),
    )
  end

  it "drops an uncolored tiling pattern and uses the supplied base components" do
    svg, ledger = render(<<~PS)
      [/Pattern /DeviceRGB] setcolorspace
      0 1 2 div 1 << /PatternType 1 /PaintType 2 >> setcolor #{fill}
    PS

    expect(svg).to include('fill="#0080ff"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped, detail: a_string_including("PatternType 1")),
    )
  end
end
