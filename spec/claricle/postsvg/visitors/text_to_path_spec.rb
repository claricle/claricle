# frozen_string_literal: true

require "spec_helper"
require "tempfile"

RSpec.describe "Text to path" do # rubocop:disable RSpec/DescribeClass
  let(:font_file) { fixture_path("fonts/postsvg-test.ttf") }
  let(:fonts) { { "PostsvgTest" => font_file } }

  def source(body, move: "10 15 moveto")
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      /PostsvgTest findfont 20 scalefont setfont
      #{move}
      #{body}
    PS
  end

  def render(body, font_map = fonts)
    Claricle::Postsvg.to_svg_with_ledger(source(body), text: :path, fonts: font_map)
  end

  def outline(svg)
    svg[/<path d="([^"]+)"/, 1]
  end

  %w[clip eoclip].each do |operator|
    context "when #{operator} precedes show" do
      let(:clipped_show) { source("50 15 lineto 50 50 lineto closepath #{operator} (A) show") }

      it "renders text at the saved origin" do
        svg = Claricle::Postsvg.to_svg(clipped_show)

        expect(svg).to match(/<text\b[^>]* x="10" y="-15"[^>]*>A<\/text>/)
      end

      it "renders the mapped glyph at the saved origin" do
        svg = Claricle::Postsvg.to_svg(clipped_show, text: :path, fonts: fonts)

        expect(svg).to include('clip-path="url(#clip1)"', "C 14 28.3333 18 28.3333 22 15 Z")
      end

      context "with an open path" do
        let(:open_path) { "0 0 moveto 50 0 lineto 50 50 lineto" }

        it "renders text at the current point as it does without clipping" do
          svg = Claricle::Postsvg.to_svg(source("#{open_path} #{operator} (A) show"), text: :text)
          unclipped = Claricle::Postsvg.to_svg(source("#{open_path} (A) show"), text: :text)
          text_element = /<text\b[^>]*>A<\/text>/

          expect(svg[text_element]).to include('x="50" y="-50"')
          expect(svg[text_element]).to eq(unclipped[text_element])
        end

        it "renders the mapped glyph at the current point as it does without clipping" do
          svg = Claricle::Postsvg.to_svg(source("#{open_path} #{operator} (A) show"), text: :path, fonts: fonts)
          unclipped = Claricle::Postsvg.to_svg(source("#{open_path} (A) show"), text: :path, fonts: fonts)
          # The painted glyph follows the clipping geometry in the SVG.
          glyph = svg.scan(/<path d="([^"]+)"/).flatten.last

          expect(glyph).to start_with("M 50 50 ")
          expect(glyph).to eq(outline(unclipped))
          expect(svg).to include('clip-path="url(#clip1)"')
        end
      end
    end
  end

  %i[text path].each do |mode|
    it "raises nocurrentpoint for show in #{mode} mode without a moveto" do
      expect { Claricle::Postsvg.to_svg_with_ledger(source("(A) show", move: ""), text: mode, fonts: fonts) }
        .to raise_error(Claricle::Postsvg::RenderError, "show: nocurrentpoint")
    end

    it "clears the current point after show then fill in #{mode} mode" do
      ps = source("0 0 moveto (A) show fill (B) show", move: "")

      expect { Claricle::Postsvg.to_svg(ps, text: mode, fonts: fonts) }
        .to raise_error(Claricle::Postsvg::RenderError, /nocurrentpoint/)
    end
  end

  it "renders text at the point set by moveto in text mode" do
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(source("(A) show"), text: :text)

    expect(svg).to match(/<text\b[^>]*>A<\/text>/)
    expect(ledger.entries).to be_empty
  end

  text_modes = %i[text path]
  {
    "stroke" => "10 10 moveto 20 20 lineto stroke",
    "fill" => "10 10 moveto 20 20 lineto 30 10 lineto fill",
    "newpath" => "10 10 moveto newpath",
  }.each do |operator, program|
    text_modes.each do |mode|
      it "raises nocurrentpoint after #{operator} in #{mode} mode" do
        ps = source("#{program} (A) show", move: "")
        expect { Claricle::Postsvg.to_svg(ps, text: mode, fonts: fonts) }
          .to raise_error(Claricle::Postsvg::RenderError, "show: nocurrentpoint")
      end
    end
  end

  {
    "lineto" => ["10 10 lineto", "10", "-10"],
    "arc" => ["50 50 10 0 360 arc", "60", "-50"],
  }.each do |operator, (program, x, y)|
    it "renders show at the point tracked after #{operator} without moveto" do
      ps = source("#{program} (A) show", move: "")
      expect(Claricle::Postsvg.to_svg(ps)).to match(/<text\b[^>]* x="#{x}" y="#{y}"[^>]*>A<\/text>/)
      expect(outline(Claricle::Postsvg.to_svg(ps, text: :path, fonts: fonts))).to start_with("M #{x} #{y.delete_prefix('-')}")
    end
  end

  it "renders consecutive shows in text mode without another moveto" do
    svg = Claricle::Postsvg.to_svg(source("(A) show (B) show"))

    expect(svg.scan(/<text\b[^>]*>([^<]+)<\/text>/).flatten).to eq(%w[A B])
  end

  it "renders consecutive mapped shows and advances the second glyph in path mode" do
    svg, ledger = render("(A) show (A) show")

    expect(svg.scan(/<path d="([^"]+)"/).flatten).to match(
      [/\AM 10 15\b/, /\AM 22 15\b/],
    )
    expect(ledger.entries).to be_empty
  end

  it "passes the renderer options to its visitor" do
    options = Claricle::Postsvg::Options.new(text: :path, fonts: fonts)
    renderer = Claricle::Postsvg::Renderer.new(Eikogram::Postscript::Source.parse(source("(A) show")), options)

    expect(renderer.visitor.options).to equal(options)
  end

  it "defaults to frozen text mode options for direct visitors" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)

    expect(visitor.options).to be_frozen
    expect(visitor.options.text).to eq(:text)
    expect(visitor.options.fonts).to be_empty
  end

  ["path", :paths].each do |mode|
    it "rejects the invalid text mode #{mode.inspect}" do
      expect { Claricle::Postsvg::Options.new(text: mode) }
        .to raise_error(ArgumentError, /text.*:text.*:path/)
    end
  end

  it "rejects symbol font-map keys" do
    expect { Claricle::Postsvg::Options.new(fonts: { PostsvgTest: font_file }) }
      .to raise_error(ArgumentError, /fonts.*String.*PostsvgTest/)
  end

  it "fills the same outline for show and charpath without recording a loss" do
    shown, show_ledger = render("(A) show")
    filled, charpath_ledger = render("(A) false charpath fill")

    expect(outline(shown)).to include("C 14 28.3333 18 28.3333 22 15 Z")
    expect(outline(shown)).to eq(outline(filled))
    expect(shown).not_to include("<text")
    expect(show_ledger.entries + charpath_ledger.entries).to be_empty
  end

  it "advances the current point and returns the scaled string width" do
    options = Claricle::Postsvg::Options.new(text: :path, fonts: fonts)
    renderer = Claricle::Postsvg::Renderer.new(
      Eikogram::Postscript::Source.parse(source("(A A) show currentpoint (A A) stringwidth")),
      options,
    )
    renderer.call

    expect(renderer.visitor.stack.last(4)).to eq([39.0, 15.0, 29.0, 0])
  end

  {
    "5 7 translate" => [5.0, 8.0],
    "2 3 scale" => [5.0, 5.0],
    "90 rotate" => [15.0, -10.0],
    "[2 0 0 3 4 6] concat" => [3.0, 3.0],
    "[2 0 0 3 4 6] setmatrix" => [3.0, 3.0],
  }.each do |transform, position|
    it "preserves the device current point across #{transform}" do
      renderer = Claricle::Postsvg::Renderer.new(
        Eikogram::Postscript::Source.parse(source("#{transform} currentpoint (A) show currentpoint")),
        Claricle::Postsvg::Options.new(text: :path, fonts: fonts),
      )
      renderer.call

      expected = position + [position[0] + 12, position[1]]
      renderer.visitor.stack.last(4).zip(expected).each do |actual, coordinate|
        expect(actual).to be_within(1e-9).of(coordinate)
      end
    end
  end

  it "uses the preserved point for show and charpath geometry under the new scale" do
    shown, = render("2 3 scale (A) show")
    filled, = render("2 3 scale (A) false charpath fill")
    commands = RoundTrip::SvgSummary.call(shown).first.fetch(:geometry).fetch(:commands)

    expect(commands.first).to eq(["M", 10.0, 85.0])
    expect(commands).to include(["C", 18.0, 45.0, 26.0, 45.0, 34.0, 85.0])
    expect(outline(shown)).to eq(outline(filled))
  end

  it "preserves glyph geometry when the transform changes again before fill" do
    shown, = render("2 3 scale (A) show")
    filled, = render("2 3 scale (A) false charpath 7 9 translate fill")

    expect(RoundTrip::SvgSummary.call(filled)).to eq(RoundTrip::SvgSummary.call(shown))
  end

  it "keeps ordinary and unmapped text at the original device position" do
    ps = source("2 3 scale (A) show")
    fallback, ledger = Claricle::Postsvg.to_svg_with_ledger(ps, text: :path)

    expect(fallback).to eq(Claricle::Postsvg.to_svg(ps))
    expect(fallback).to include('x="10" y="-15"')
    expect(ledger.entries.map(&:kind)).to eq([:approximated])
    expect(ledger.entries.first.detail).to start_with("unsupported font")
  end

  it "keeps relative moves and restored points in the active user coordinates" do
    renderer = Claricle::Postsvg::Renderer.new(
      Eikogram::Postscript::Source.parse(source("gsave 2 3 scale 1 2 rmoveto currentpoint grestore currentpoint")),
      Claricle::Postsvg::Options.new,
    )
    renderer.call

    expect(renderer.visitor.stack.last(4)).to eq([6.0, 7.0, 10.0, 15.0])
  end

  it "preserves relative path segments when returning to the original matrix" do
    parsed = Eikogram::Postscript::Source.parse(
      source("2 3 scale 1 2 rmoveto 4 5 rlineto [1 0 0 1 0 0] setmatrix currentpoint stroke"),
    )
    renderer = Claricle::Postsvg::Renderer.new(parsed, Claricle::Postsvg::Options.new)
    svg = renderer.call

    expect(renderer.visitor.stack.last(2)).to eq([20.0, 36.0])
    expect(svg).to include('d="M 10 15 m 2 6 l 8 15"')
  end

  it "advances from the preserved endpoint after a second transform change" do
    renderer = Claricle::Postsvg::Renderer.new(
      Eikogram::Postscript::Source.parse(source("2 3 scale (A) show 2 1 scale (A) show currentpoint")),
      Claricle::Postsvg::Options.new(text: :path, fonts: fonts),
    )
    renderer.call

    expect(renderer.visitor.stack.last(2)).to eq([20.5, 5.0])
  end

  context "with hex-string operands" do
    {
      "<41>" => "A",
      "<41 20\n41>" => "A A",
      "<412>" => "A ",
      "<4a4B>" => "JK",
      "<>" => "",
    }.each do |operand, text|
      it "renders #{operand.inspect} as its decoded text in default mode" do
        svg, ledger = Claricle::Postsvg.to_svg_with_ledger(source("#{operand} show"))

        expect(svg).to eq(Claricle::Postsvg.to_svg(source("(#{text}) show")))
        expect(ledger.entries).to be_empty
      end
    end

    { "<41>" => "A", "<412041>" => "A A", "<412>" => "A " }.each do |operand, text|
      it "uses identical outlines for #{operand} show and charpath" do
        shown, show_ledger = render("#{operand} show")
        filled, charpath_ledger = render("#{operand} false charpath fill")
        literal, = render("(#{text}) show")

        expect(shown).to eq(literal)
        expect(outline(shown)).to eq(outline(filled))
        expect(shown).not_to include("<text")
        expect(show_ledger.entries + charpath_ledger.entries).to be_empty
      end
    end

    ["show", "false charpath"].each do |operator|
      it "consumes the hex string and uses real advances for #{operator} and stringwidth" do
        renderer = Claricle::Postsvg::Renderer.new(
          Eikogram::Postscript::Source.parse(source("<412041> #{operator} currentpoint <412041> stringwidth")),
          Claricle::Postsvg::Options.new(text: :path, fonts: fonts),
        )
        renderer.call

        expect(renderer.visitor.stack.last(4)).to eq([39.0, 15.0, 29.0, 0])
        expect(renderer.visitor.stack.grep(Eikogram::Postscript::Model::Literals::HexLiteral)).to be_empty
      end
    end

    it "keeps decoded text and declares exactly one loss for an unmapped font" do
      svg, ledger = render("<41> show", {})

      expect(svg).to eq(Claricle::Postsvg.to_svg(source("(A) show")))
      expect(ledger.entries.map { |entry| [entry.feature, entry.kind, entry.detail] }).to eq(
        [["show", :approximated, "unsupported font PostsvgTest: no font mapping, text not converted to paths"]],
      )
    end
  end

  it "records one approximated loss when an unmapped font stays as text" do
    svg, ledger = render("(A) show", {})

    expect(svg).to eq(Claricle::Postsvg.to_svg(source("(A) show")))
    expect(ledger.entries.map { |entry| [entry.feature, entry.kind, entry.detail] }).to eq(
      [["show", :approximated, "unsupported font PostsvgTest: no font mapping, text not converted to paths"]],
    )
  end

  it "keeps and records each consecutive show with an unmapped font" do
    svg, ledger = render("(A) show (B) show", {})

    expect(svg.scan(/<text\b[^>]*>([^<]+)<\/text>/).flatten).to eq(%w[A B])
    expect(ledger.entries.map { |entry| [entry.feature, entry.kind] })
      .to eq([["show", :approximated], ["show", :approximated]])
  end

  {
    "discarded" => "(A) false charpath newpath",
    "used for clipping" => "(A) true charpath clip 0 0 moveto 100 0 lineto 100 100 lineto 0 100 lineto closepath fill",
  }.each do |use, body|
    it "drops an unresolved glyph outline when charpath is #{use} without painting text" do
      svg, ledger = render(body, {})

      expect(svg).to eq(Claricle::Postsvg.to_svg(source(body)))
      expect(ledger.entries.map { |entry| [entry.feature, entry.kind, entry.detail] }).to eq(
        [["charpath", :dropped, "unsupported font PostsvgTest: no font mapping, glyph outlines dropped"]],
      )
    end
  end

  it "raises a Claricle::Postsvg error naming a missing mapped font and its path" do
    missing = fixture_path("fonts/not-present.ttf")

    expect { render("(A) show", { "PostsvgTest" => missing }) }
      .to raise_error(Claricle::Postsvg::Error, /PostsvgTest.*#{Regexp.escape(missing)}/)
  end

  [12, 100, 400].each do |length|
    it "raises a Claricle::Postsvg error naming a mapped font truncated to #{length} bytes and its path" do
      Tempfile.create(["postsvg-truncated-font", ".ttf"]) do |file|
        File.binwrite(file.path, File.binread(font_file, length))

        expect { render("(A) show", { "PostsvgTest" => file.path }) }
          .to raise_error(Claricle::Postsvg::RenderError, /cannot read font "PostsvgTest" at #{Regexp.escape(file.path.inspect)}:/)
      end
    end
  end

  {
    "an empty file" => "",
    "a text file" => "this is not a font" * 50,
    "a zero-filled file" => "\x00" * 840,
  }.each do |description, contents|
    it "raises a Claricle::Postsvg error naming the mapped font and path for #{description}" do
      Tempfile.create(["postsvg-invalid-font", ".ttf"]) do |file|
        File.binwrite(file.path, contents)

        expect { render("(A) show", { "PostsvgTest" => file.path }) }
          .to raise_error(Claricle::Postsvg::RenderError, /cannot read font "PostsvgTest" at #{Regexp.escape(file.path.inspect)}:/)
      end
    end
  end

  it "raises a Claricle::Postsvg error naming the mapped font and path for /dev/null" do
    expect { render("(A) show", { "PostsvgTest" => "/dev/null" }) }
      .to raise_error(Claricle::Postsvg::RenderError, %r{cannot read font "PostsvgTest" at "/dev/null":})
  end

  %w[show stringwidth].each do |operator|
    it "names the mapped font and path when #{operator} reads corrupt horizontal metrics" do
      Tempfile.create(["postsvg-bad-metrics", ".ttf"]) do |file|
        data = File.binread(font_file)
        # The fixture's hhea directory entry stores its table offset at byte 8.
        hhea_entry = data.index("hhea")
        hhea_offset = data.byteslice(hhea_entry + 8, 4).unpack1("N")
        data[hhea_offset + 34, 2] = "\x00\x00" # numberOfHMetrics
        File.binwrite(file.path, data)

        expect { render("(A) #{operator}", { "PostsvgTest" => file.path }) }
          .to raise_error(Claricle::Postsvg::RenderError, /PostsvgTest.*#{Regexp.escape(file.path.inspect)}.*numberOfHMetrics/)
      end
    end
  end
end
