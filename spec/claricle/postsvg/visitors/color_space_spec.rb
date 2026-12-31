# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::Visitors::PsVisitor::Color do # rubocop:disable RSpec/SpecFilePathFormat
  let(:fill) { "newpath 0 0 moveto 20 0 lineto 20 20 lineto closepath fill" }

  # A stated bounding box keeps the default-page-size entry out of the
  # ledger, so each example sees only its color-space entries.
  def render(source)
    header = source.include?("%%BoundingBox") ? "" : "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 200 200\n"
    Claricle::Postsvg::Renderer.call_with_ledger(Eikogram::Ps::Source.parse(header + source))
  end

  %w[shfill setcolorspace setcolor setpattern].each do |keyword|
    it "preserves the current paint and color space when #{keyword} has no operands" do
      svg, ledger = render("/DeviceRGB setcolorspace 1 0 0 setcolor #{keyword} #{fill} 0 1 0 setcolor #{fill}")

      expect(svg.scan(/<path [^>]*fill="([^"]+)"/).flatten).to eq(%w[#ff0000 #00ff00])
      expect(ledger.entries).to contain_exactly(have_attributes(feature: keyword, kind: :dropped))
    end
  end

  it "renders the device colors in the color shading fixture" do
    fixture = File.expand_path("../../../fixtures/ps2svg/new_tests/06_color_shading.ps", __dir__)
    svg, ledger = render(File.read(fixture))

    expect(svg).to include('fill="#00ff00"')
    expect(ledger.entries).to include(have_attributes(feature: "DeviceCMYK", kind: :approximated))
  end

  it "reads computed RGB components from the runtime stack without a loss" do
    svg, ledger = render("/DeviceRGB setcolorspace 1 2 div 0 1 setcolor #{fill}")

    expect(svg).to include('fill="#8000ff"')
    expect(ledger.entries).to be_empty
  end

  it "also consumes runtime operands when both keywords arrive as unknown operators" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.stack << "/DeviceRGB"
    Eikogram::Ps::Model::UnknownOperator.new(keyword: "setcolorspace").accept(visitor, nil)
    visitor.stack.push(1, 0, 0)
    Eikogram::Ps::Model::UnknownOperator.new(keyword: "setcolor").accept(visitor, nil)

    expect(visitor.graphics.current.fill_color).to eq(Eikogram::Ps::Color.rgb(1, 0, 0))
    expect(visitor.stack).to be_empty
    expect(visitor.ledger.entries).to be_empty
  end

  it "clamps Indexed lookup indices and records no loss for an RGB palette" do
    svg, ledger = render("[/Indexed /DeviceRGB 1 <000000ff0000>] setcolorspace 5 setcolor #{fill}")

    expect(svg).to include('fill="#ff0000"')
    expect(ledger.entries).to be_empty
  end

  it "evaluates an Indexed lookup procedure in the base space" do
    svg, ledger = render("[/Indexed /DeviceRGB 1 { pop 0 1 0 }] setcolorspace 0 setcolor #{fill}")

    expect(svg).to include('fill="#00ff00"')
    expect(ledger.entries).to be_empty
  end

  it "restores the Indexed procedure and clamps a negative index before calling it" do
    svg, ledger = render(<<~PS)
      [/Indexed /DeviceRGB 1 { 0.5 add 0 0 }] setcolorspace
      gsave /DeviceGray setcolorspace 0.5 setcolor #{fill} grestore
      -2 setcolor #{fill}
      1 setcolor #{fill}
    PS

    expect(svg.scan(/fill="(#[0-9a-f]{6})"/).flatten).to eq(%w[#808080 #800000 #ff0000])
    expect(ledger.entries).to be_empty
  end

  it "records only the CMYK conversions for the initial and selected palette entries" do
    svg, ledger = render("[/Indexed /DeviceCMYK 1 <000000ff ff000000>] setcolorspace 1 setcolor #{fill}")

    expect(svg).to include('fill="#00ffff"')
    expect(ledger.entries.size).to eq(2)
    expect(ledger.entries).to all(have_attributes(feature: "DeviceCMYK", kind: :approximated))
  end

  ["/UnknownSpace", "[/Indexed /UnknownSpace 1 <00ff>]", "[/Indexed /UnknownSpace 1 { pop 1 }]"].each do |space|
    it "consumes exactly one operand per setcolor in #{space}" do
      visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
      visitor.visit_program(Eikogram::Ps::Source.parse("42 #{space} setcolorspace 1 setcolor 0 setcolor"))

      expect(visitor.stack).to eq([42])
    end

    it "drops #{space} once and paints black from selection onward" do
      svg, ledger = render("1 0 0 setrgbcolor #{space} setcolorspace #{fill} 1 setcolor #{fill}")

      expect(svg.scan('fill="#000000"').size).to eq(2)
      expect(ledger.entries).to contain_exactly(
        have_attributes(feature: "setcolorspace", kind: :dropped, direction: "ps_to_svg",
                        detail: "unsupported color space UnknownSpace: using black"),
      )
    end
  end

  it "keeps the saved gray value available after an unknown space's setcolor" do
    svg, ledger = render(<<~PS)
      0.5 /UnknownSpace setcolorspace 1 setcolor
      /DeviceGray setcolorspace setcolor #{fill}
    PS

    expect(svg).to include('fill="#808080"')
    expect(ledger.entries).to contain_exactly(have_attributes(feature: "setcolorspace", kind: :dropped))
  end

  it "restores the CMYK space after grestore" do
    svg, ledger = render(<<~PS)
      /DeviceCMYK setcolorspace
      gsave /DeviceGray setcolorspace 0.5 setcolor #{fill} grestore
      1 0 0 0 setcolor #{fill}
    PS

    expect(svg).to include('fill="#808080"', 'fill="#00ffff"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "DeviceCMYK", kind: :approximated, detail: a_string_including("profile-free")),
    )
  end

  it "evaluates a Separation tint and records the named colorant" do
    svg, ledger = render("[/Separation /Spot /DeviceRGB { 0 0 }] setcolorspace 1 setcolor #{fill}")

    expect(svg).to include('fill="#ff0000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :approximated, detail: a_string_including("Separation Spot")),
    )
  end

  it "transforms a computed Separation tint through DeviceGray" do
    svg, ledger = render(<<~PS)
      [/Separation /Spot /DeviceGray { 1 exch sub }] setcolorspace
      1 4 div setcolor #{fill}
    PS

    expect(svg).to include('fill="#bfbfbf"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "setcolorspace", kind: :approximated, direction: "ps_to_svg",
                      detail: "Separation Spot: using alternate color space"),
    )
  end

  it "uses the DeviceN colorants in order and records both CMYK conversions" do
    svg, ledger = render(<<~PS)
      [/DeviceN [/InkA /InkB] /DeviceCMYK { exch 0 0 }] setcolorspace
      0.25 1 setcolor #{fill}
    PS

    expect(svg).to include('fill="#00bfff"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "setcolorspace", kind: :approximated,
                      detail: "DeviceN InkA, InkB: using alternate color space"),
      have_attributes(feature: "DeviceCMYK", kind: :approximated),
      have_attributes(feature: "DeviceCMYK", kind: :approximated),
    )
  end

  it "clamps each tint before running the DeviceN procedure" do
    svg, = render(<<~PS)
      [/DeviceN [/InkA /InkB] /DeviceGray { add 2 div }] setcolorspace
      -1 3 setcolor #{fill}
    PS

    expect(svg).to include('fill="#808080"')
  end

  { "None" => "none", "All" => "#bfbfbf" }.each do |name, paint|
    it "paints Separation /#{name} without executing the tint procedure" do
      svg, ledger = render("[/Separation /#{name} /DeviceGray { 0 div }] setcolorspace 0.25 setcolor #{fill}")

      expect(svg).to include(%(fill="#{paint}"))
      expect(ledger.entries).to contain_exactly(
        have_attributes(feature: "setcolorspace", kind: :approximated, detail: a_string_including("Separation #{name}")),
      )
    end
  end

  it "uses both DeviceN tint operands in the alternate space" do
    svg, ledger = render(<<~PS)
      [/DeviceN [/InkA /InkB] /DeviceRGB { 0 }] setcolorspace
      0.5 1 setcolor #{fill}
    PS

    expect(svg).to include('fill="#80ff00"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :approximated, detail: a_string_including("DeviceN InkA, InkB")),
    )
  end

  {
    "Separation Spot" => "/Separation /Spot",
    "DeviceN Spot" => "/DeviceN [/Spot]",
  }.each do |label, space|
    it "records a #{label} tint failure after the initial tint succeeds" do
      svg, ledger = render(<<~PS)
        [#{space} /DeviceRGB {dup 0.5 lt {pop 0 0} {dup dup} ifelse}] setcolorspace
        0.25 setcolor #{fill}
      PS

      expect(svg).to include('fill="#000000"')
      expect(ledger.entries).to contain_exactly(
        have_attributes(feature: "setcolorspace", kind: :approximated,
                        detail: "#{label}: using alternate color space"),
        have_attributes(feature: "setcolor", kind: :dropped,
                        detail: "unsupported tint transform for #{label}: using black"),
      )
    end
  end

  [
    "0 div", "dup", "pop", "pop pop 1", "pop (red)", "pop 1e300 1e300 mul", "quit",
    "clear pop 1", "clear dup pop 1", "pop dup pop 1",
    # A negative component count would raise ArgumentError in Array#pop.
    "pop [/ICCBased << /N -1 >>] setcolorspace 0 setcolor"
  ].each do |procedure|
    it "drops a broken tint { #{procedure} } without disturbing the surrounding program" do
      svg, ledger = render(<<~PS)
        0.5 [/Separation /Spot /DeviceGray { #{procedure} }] setcolorspace
        0.25 setcolor #{fill}
        /DeviceGray setcolorspace setcolor #{fill}
      PS

      expect(svg.scan(/fill="(#[0-9a-f]{6})"/).flatten).to eq(%w[#000000 #808080])
      expect(ledger.entries).to contain_exactly(
        have_attributes(feature: "setcolorspace", kind: :dropped,
                        detail: "unsupported tint transform for Separation Spot: using black"),
      )
    end
  end

  it "allows a DeviceN tint to clear its inputs and return a valid gray component" do
    svg, ledger = render(<<~PS)
      [/DeviceN [/A /B] /DeviceGray { clear 0.25 }] setcolorspace
      0.5 1 setcolor #{fill}
    PS

    expect(svg).to include('fill="#404040"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :approximated, detail: "DeviceN A, B: using alternate color space"),
    )
  end

  it "restores the path and definitions when a tint fails after drawing" do
    svg, ledger = render(<<~PS)
      /saved 0.5 def
      newpath 0 0 moveto 20 0 lineto 20 20 lineto closepath
      [/Separation /Spot /DeviceGray {
        /saved 1 def 0 0 moveto 1 1 lineto stroke 0 div
      }] setcolorspace fill
      /DeviceGray setcolorspace saved setcolor #{fill}
    PS

    expect(svg.scan(/fill="(#[0-9a-f]{6})"/).flatten).to eq(%w[#000000 #808080])
    expect(svg.scan("<path").size).to eq(2)
    expect(ledger.entries).to contain_exactly(have_attributes(kind: :dropped))
  end

  it "records the first successful approximation after the initial tint fails" do
    svg, ledger = render(<<~PS)
      [/Separation /Spot /DeviceGray { dup 0.5 gt { pop } if }] setcolorspace
      0.25 setcolor #{fill}
    PS

    expect(svg).to include('fill="#404040"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "setcolorspace", kind: :dropped),
      have_attributes(feature: "setcolor", kind: :approximated,
                      detail: "Separation Spot: using alternate color space"),
    )
  end

  it "charges the initial and selected tints to the same procedure step budget" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 4)
    svg, ledger = render("[/Separation /Spot /DeviceGray { 1 exch sub }] setcolorspace 0.25 setcolor #{fill}")

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "setcolorspace", kind: :approximated),
      have_attributes(feature: "setcolor", kind: :dropped),
    )
  end

  it "counts the calling procedure toward the tint recursion limit" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_RECURSION", 1)
    svg, ledger = render("{ [/Separation /Spot /DeviceGray { }] setcolorspace } exec #{fill}")

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries).to contain_exactly(have_attributes(feature: "setcolorspace", kind: :dropped))
  end

  it "deduplicates axial shadings and records no loss for RGB gradient stops" do
    shading = <<~PS
      << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Extend [true true]
         /Function << /FunctionType 2 /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >> shfill
    PS
    svg, ledger = render(shading * 2)

    expect(svg.scan("<linearGradient").length).to eq(1)
    expect(svg.scan('fill="url(#grad1)"').length).to eq(2)
    expect(svg).to include('gradientUnits="userSpaceOnUse"', 'x2="100"',
                           'offset="0" stop-color="#ff0000"', 'offset="1" stop-color="#0000ff"')
    expect(ledger.entries).to be_empty
  end

  it "preserves the two circle centers and radii of radial shadings" do
    svg, ledger = render(<<~PS)
      << /ShadingType 3 /ColorSpace /DeviceGray /Coords [12 15 4 20 25 40] /Extend [true true]
         /Function << /FunctionType 2 /C0 [0] /C1 [1] /N 1 >> >> shfill
    PS

    expect(svg).to include('<radialGradient id="grad1"', 'fr="4"',
                           'cx="20" cy="25" r="40"', 'fx="12" fy="15"', 'fill="url(#grad1)"')
    expect(ledger.entries).to be_empty
  end

  it "uses a shading pattern's gradient for the next fill" do
    svg, ledger = render(<<~PS)
      /Pattern setcolorspace
      << /PatternType 2 /Shading
         << /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 20 0] /Extend [true true]
            /Function << /FunctionType 2 /C0 [0] /C1 [1] /N 1 >> >> >> setpattern
      #{fill}
    PS

    expect(svg).to include('<linearGradient id="grad1"', 'fill="url(#grad1)"')
    expect(ledger.entries).to be_empty
  end

  it "uses the first available stop as flat paint for an unsupported shading" do
    svg, ledger = render(<<~PS)
      << /ShadingType 4 /ColorSpace /DeviceRGB
         /Function << /C0 [0 1 0] >> >> shfill
    PS

    expect(svg).to include('fill="#00ff00"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped,
                      detail: "unsupported shading type 4: using first stop color"),
    )
  end

  it "uses the underlying color of an uncolored tiling pattern" do
    svg, ledger = render(<<~PS)
      [/Pattern /DeviceRGB] setcolorspace
      1 0 0 << /PatternType 1 /PaintType 2 >> setpattern
      #{fill}
    PS

    expect(svg).to include('fill="#ff0000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped,
                      detail: "unsupported uncolored tiling pattern (PatternType 1): using its underlying color"),
    )
  end

  it "retains the previous color for a colored tiling pattern" do
    svg, ledger = render("0 0 1 setrgbcolor /Pattern setcolorspace << /PatternType 1 /PaintType 1 >> setpattern #{fill}")

    expect(svg).to include('fill="#0000ff"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped,
                      detail: "unsupported colored tiling pattern (PatternType 1): using current color"),
    )
  end

  it "uses initial black for a colored tiling pattern with no previous color" do
    svg, ledger = render("/Pattern setcolorspace << /PatternType 1 /PaintType 1 >> setpattern #{fill}")

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped,
                      detail: "unsupported colored tiling pattern (PatternType 1): using current color"),
    )
  end

  {
    "ICCBased" => "[/ICCBased << /N 3 >>] setcolorspace 30 30 0.2 0.4 0.6 setcolor",
    "CalGray" => "[/CalGray << /WhitePoint [1 1 1] >>] setcolorspace 30 30 0.5 setcolor",
  }.each do |family, prefix|
    it "consumes every #{family} component in setcolor" do
      visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
      visitor.visit_program(Eikogram::Ps::Source.parse(prefix))

      expect(visitor.stack).to eq([30, 30])
      expect(visitor.ledger.entries).to contain_exactly(
        have_attributes(kind: :approximated, detail: "unsupported color space #{family}: using black"),
      )
    end
  end

  it "clips a shading whose Extend is the default false without recording padding loss" do
    svg, ledger = render(<<~PS)
      << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0]
         /Function << /FunctionType 2 /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >> shfill
    PS

    expect(svg).to include('fill="url(#grad1)"')
    expect(svg).to include('clip-path="url(#clip1)"')
    expect(ledger.entries).to be_empty
  end

  it "evaluates the shading function at the Domain ends for the stops" do
    svg, ledger = render(<<~PS)
      << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Extend [true true]
         /Domain [0.5 1] /Function << /FunctionType 2 /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >> shfill
    PS

    expect(svg).to include('offset="0" stop-color="#800080"', 'offset="1" stop-color="#0000ff"')
    expect(ledger.entries).to be_empty
  end

  it "installs [/Pattern currentcolorspace] when setpattern runs outside a Pattern space" do
    svg, ledger = render(<<~PS)
      /DeviceRGB setcolorspace
      1 0 0 << /PatternType 1 /PaintType 2 >> setpattern
      #{fill}
    PS

    expect(svg).to include('fill="#ff0000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(kind: :dropped,
                      detail: "unsupported uncolored tiling pattern (PatternType 1): using its underlying color"),
    )
  end

  it "names a string Separation colorant in the ledger" do
    _svg, ledger = render("[/Separation (Spot) /DeviceRGB { pop 0 1 0 }] setcolorspace 1 setcolor #{fill}")

    expect(ledger.entries.map(&:detail)).to eq(["Separation Spot: using alternate color space"])
  end

  it "resolves program definitions inside a Separation tint transform" do
    svg, ledger = render("/red 1 def [/Separation /Spot /DeviceRGB {pop red 0 0}] setcolorspace 1 setcolor #{fill}")

    expect(svg).to include('fill="#ff0000"')
    expect(ledger.entries.map(&:detail)).to eq(["Separation Spot: using alternate color space"])
  end

  it "records an unevaluable tint transform once per space" do
    svg, ledger = render("[/Separation /Spot /DeviceRGB {pop undefinedname 0 0}] setcolorspace 1 setcolor #{fill}")

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries.map(&:detail)).to eq(["unsupported tint transform for Separation Spot: using black"])
  end

  it "records black fallback when a tint transform calls a recursive procedure" do
    svg, ledger = render("/f {f} def [/Separation /Spot /DeviceRGB {f}] setcolorspace #{fill}")

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries).to contain_exactly(
      have_attributes(feature: "setcolorspace", kind: :dropped,
                      detail: "unsupported tint transform for Separation Spot: using black"),
    )
  end

  it "records another tint fallback after a successful color clears the failure" do
    _svg, ledger = render(<<~PS)
      [/Separation /Spot /DeviceRGB {dup 0.5 lt {pop 0 0} {dup dup} ifelse}] setcolorspace
      0.25 setcolor 1 setcolor 0.25 setcolor #{fill}
    PS

    expect(ledger.entries.map(&:detail)).to eq([
                                                 "Separation Spot: using alternate color space",
                                                 "unsupported tint transform for Separation Spot: using black",
                                                 "unsupported tint transform for Separation Spot: using black",
                                               ])
  end

  it "sets an Indexed space's initial color to entry 0" do
    svg, ledger = render("1 0 0 setrgbcolor [/Indexed /DeviceRGB 1 <00ff00 0000ff>] setcolorspace #{fill}")

    expect(svg).to include('fill="#00ff00"')
    expect(ledger.entries).to be_empty
  end

  it "sets a Separation space's initial color to tint 1" do
    svg, ledger = render("1 0 0 setrgbcolor [/Separation /Spot /DeviceGray { 1 exch sub }] setcolorspace #{fill}")

    expect(svg).to include('fill="#000000"')
    expect(ledger.entries).to contain_exactly(have_attributes(kind: :approximated))
  end

  it "paints nothing for a shading in a Separation None space" do
    svg, ledger = render(<<~PS)
      << /ShadingType 2 /ColorSpace [/Separation /None /DeviceRGB { dup dup }] /Coords [0 0 100 0]
         /Function << /FunctionType 2 /C0 [0] /C1 [1] /N 1 >> >> shfill
    PS

    expect(svg).not_to include("<path", "stop-color=\"none\"")
    expect(ledger.entries).to contain_exactly(have_attributes(kind: :dropped))
  end
end
