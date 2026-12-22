# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe ConverterFuzz do
  around do |example|
    Timeout.timeout(15) { example.run }
  end

  def expect_conversion(source, label)
    %i[to_svg to_svg_with_ledger].map do |entry|
      result = begin
        Claricle::Postsvg.public_send(entry, source)
      rescue Claricle::Postsvg::Error => e
        next e
      end
      if entry == :to_svg_with_ledger
        expect(result).to be_an(Array)
        expect(result.last).to be_a(Claricle::Postsvg::Ledger)
        result = result.first
      end
      expect(result).to be_a(String).and include("<svg", "</svg>")
      result
    ensure
      warn "#{entry} #{label} source=#{source.inspect}" if $!
    end
  end

  it "reports the reproducer and propagates untyped failures" do
    allow(Claricle::Postsvg).to receive(:to_svg_with_ledger).and_raise(TypeError, "unexpected")
    expect do
      expect_conversion("1 2 add", "seed=42 iteration=3")
    end.to raise_error(TypeError, "unexpected")
      .and output(/seed=42 iteration=3 source="1 2 add"/).to_stderr
  end

  it "renders seeded drawings consistently with and without a ledger" do
    described_class.each_program do |source, copies, label|
      svg, recorded = expect_conversion(source, label)
      context = "#{label} source=#{source.inspect}"
      expect(svg).to include("<path"), context
      expect(svg.scan(" l ").size).to eq(copies), context
      expect(recorded).to eq(svg), context
    end
  end

  it "returns SVG or a typed error for seeded arithmetic programs" do
    described_class.each_calculation do |source, label|
      expect_conversion(source, label)
    end
  end

  [
    "/x /x def x 1 add",
    "/a /b def /b /a def a 1 add",
    "/x /x def 1 x add",
  ].each do |source|
    it "rejects cyclic numeric names in #{source}" do
      expect(expect_conversion(source, "cyclic names")).to all(be_a(Claricle::Postsvg::RecursionLimitError))
    end
  end

  { "/k 2 def k" => 2, "/x 3 def x" => 3 }.each do |count, paths|
    it "uses the named repeat count in #{count}" do
      source = "#{count} { newpath 0 0 moveto 1 1 lineto stroke } repeat"
      expect_conversion(source, "named repeat count").each do |svg|
        expect(svg.scan("<path").size).to eq(paths)
      end
    end
  end

  it "resolves numeric aliases without treating repeated uses as cycles" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(Eikogram::Postscript::Source.parse("/a /b def /b 7 def a a add"))
    expect(visitor.stack.last).to eq(14)
  end

  ["(abc)", "[1 2]"].product(["1e30 1", "0 1e30"]).each do |operand, interval|
    it "rejects an oversized getinterval for #{operand} #{interval}" do
      expect(expect_conversion("#{operand} #{interval} getinterval", "interval bounds"))
        .to all(be_a(Claricle::Postsvg::RenderError))
    end
  end

  { "(abc) 1 2" => "bc", "(abc) 3 0" => "",
    "[1 2] 0 2" => [1, 2], "[1 2] 2 0" => [] }.each do |operands, expected|
    it "preserves valid getinterval boundaries for #{operands}" do
      visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
      visitor.visit_program(Eikogram::Postscript::Source.parse("#{operands} getinterval"))
      result = visitor.stack.last
      result = result.map(&:value) if result.is_a?(Array)
      expect(result).to eq(expected)
    end
  end

  [
    "1 4095 bitshift dup add",
    "1 4095 bitshift neg dup add",
    "1 4095 bitshift dup neg sub",
    "1 4095 bitshift neg dup neg sub",
  ].each do |source|
    it "bounds integer addition and subtraction in #{source}" do
      expect(expect_conversion(source, "integer growth")).to all(be_a(Claricle::Postsvg::SizeLimitError))
    end
  end

  ["1 add", "-1 sub"].each do |operation|
    it "allows a 4096-bit integer result from #{operation}" do
      visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
      visitor.visit_program(Eikogram::Postscript::Source.parse("1 4095 bitshift #{operation} -4095 bitshift"))
      expect(visitor.stack).to eq([1])
    end
  end

  it "accepts seeded finite numeric operations and computed indices" do
    described_class.each_numeric_example do |source, label|
      expect(expect_conversion(source, label)).to all(be_a(String)), "#{label} source=#{source.inspect}"
    end
  end

  [
    "-1 ln", "-1 log",
    "1e300 1e300 mul round", "1e300 1e300 mul floor",
    "1e300 1e300 mul ceiling", "1e300 1e300 mul truncate",
    "1e300 1e300 mul 2 idiv", "1e300 1e300 mul 1 mod",
    "1 1e300 1e300 mul bitshift",
    "1e300 1e300 mul neg 1e300 1e300 mul add 2 idiv",
    "[1 2 3] 1e300 1e300 mul get"
  ].each do |source|
    it "rejects invalid runtime operands in #{source}" do
      expect(expect_conversion(source, "QA")).to all(be_a(Claricle::Postsvg::RenderError))
    end
  end

  it "renders after a roll with a shift larger than a machine integer" do
    expect(expect_conversion("1 2 3 1 1e30 roll", "QA")).to all(include("</svg>"))
  end

  [
    "-8 0.5 exp string",
    "-8 0.5 exp index",
    "-8 0.5 exp sqrt",
    "-8 0.5 exp 1 lt",
    "-8 0.5 exp 1 gt { } if",
    "-8 0.5 exp { } repeat",
  ].product(%i[to_svg to_svg_with_ledger]).each do |source, entry|
    it "reports a typed error for a complex result in #{source} through #{entry}" do
      expect { Claricle::Postsvg.public_send(entry, source) }.to raise_error(Claricle::Postsvg::RenderError)
    end
  end

  it "consumes roll arguments and uses the signed shift modulo the count" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(Eikogram::Postscript::Source.parse("9 1 2 3 3 -4 roll"))
    expect(visitor.stack).to eq([9, 2, 3, 1])
  end

  it "uses a computed runtime index for get" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(Eikogram::Postscript::Source.parse("(abc) 0 1 add get"))
    expect(visitor.stack).to eq([98])
  end

  it "returns SVG or a typed error for fixed conversion examples" do
    ["0 0 moveto 1 1 lineto stroke", "1 0 div", "{"].each do |source|
      expect_conversion(source, "fixed")
    end
  end

  it "renders 32,768 segments without accumulating consumed coordinates" do
    lines = "1 2 lineto\n" * 32_768
    source = "0 0 moveto\n#{lines}stroke"
    svg = Claricle::Postsvg.to_svg(source)
    expect(svg.scan("<path").size).to eq(1)
    expect(svg.scan("L 1 2").size).to eq(32_768)
  end

  { "moveto" => [1, 2], "lineto" => [1, 2], "curveto" => [1, 2, 3, 4, 5, 6] }.each do |operator, coordinates|
    it "consumes #{operator} coordinates once, preserving matching values below them" do
      operands = coordinates.join(" ")
      visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
      visitor.visit_program(Eikogram::Postscript::Source.parse("0 0 moveto #{operands} #{operands} #{operator}"))
      expect(visitor.stack).to eq(coordinates)
    end
  end

  it "does not charge straight-line drawing to the procedure budget" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 3)
    expect(Claricle::Postsvg.to_svg("0 0 moveto 1 2 lineto stroke")).to include("M 0 0 L 1 2")
  end

  {
    "1 4096 bitshift" => Claricle::Postsvg::SizeLimitError,
    "1 4095 bitshift 1 bitshift" => Claricle::Postsvg::SizeLimitError,
    "-1 string" => Claricle::Postsvg::RenderError,
    "1e300 string" => Claricle::Postsvg::SizeLimitError,
    "1 1e300 index" => Claricle::Postsvg::StackUnderflowError,
    "0 scale 0 0 moveto 1 1 lineto stroke" => Claricle::Postsvg::RenderError,
    "0 0 moveto 1e400 1e400 rlineto stroke" => Claricle::Postsvg::RenderError,
    "1e400 0 translate 0 0 moveto (a) show" => Claricle::Postsvg::RenderError,
    "0 1e400 translate 0 0 moveto (a) show" => Claricle::Postsvg::RenderError,
    "1e400 1 scale 0 0 moveto (a) show" => Claricle::Postsvg::RenderError,
    "[1e400 0 0 1 0 0] setmatrix 0 0 moveto (a) show" => Claricle::Postsvg::RenderError,
    "0 0 1e400 0 90 arc (a) show" => Claricle::Postsvg::RenderError,
    "1e400 1e400 1 0 90 arc (a) show" => Claricle::Postsvg::RenderError,
    "1e400 1 1 sethsbcolor" => Claricle::Postsvg::RenderError,
    "-1e400 1 1 sethsbcolor" => Claricle::Postsvg::RenderError,
    "1 1e400 0 sethsbcolor" => Claricle::Postsvg::RenderError,
    "1 1 1e400 sethsbcolor" => Claricle::Postsvg::RenderError,
    "/Helvetica findfont 1e400 scalefont setfont 0 0 moveto (abc) show" => Claricle::Postsvg::RenderError,
  }.each do |source, error|
    it "reports a typed error for #{source}" do
      expect(expect_conversion(source, "QA")).to all(be_a(error))
    end
  end

  %i[to_svg to_svg_with_ledger].product(["", "%!PS\n%%BoundingBox: 0 0 10 10\n"]).each do |entry, header|
    it "rejects a non-finite line width through #{entry} with header #{header.inspect}" do
      source = "#{header}1e400 setlinewidth 0 0 moveto 1 1 lineto stroke"
      expect { Claricle::Postsvg.public_send(entry, source) }
        .to raise_error(Claricle::Postsvg::RenderError, "non-finite line width")
    end
  end

  ["0 0 1e400 1e400", "-1e308 -1e308 1e308 1e308"].each do |bounds|
    it "rejects non-finite viewBox dimensions from #{bounds}" do
      source = "%!PS\n%%BoundingBox: #{bounds}\n0 0 moveto 1 1 lineto stroke"
      expect(expect_conversion(source, "QA")).to all(be_a(Claricle::Postsvg::RenderError))
    end
  end

  it "bounds repeated integer squaring at the first oversized product" do
    expect(expect_conversion("2 12 { dup mul } repeat", "integer squaring"))
      .to all(be_a(Claricle::Postsvg::SizeLimitError))
  end

  it "allows a 4096-bit integer product" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(Eikogram::Postscript::Source.parse("1 4094 bitshift 2 mul -4095 bitshift"))
    expect(visitor.stack).to eq([1])
  end

  it "allows a 4096-bit result and shifts it back down" do
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(Eikogram::Postscript::Source.parse("1 4095 bitshift -4095 bitshift"))
    expect(visitor.stack).to eq([1])
  end

  def expect_parser_contract(source, error_class, label)
    failure = begin
      expect(Claricle::Postsvg.to_svg(source)).to be_a(String).and include("<svg", "</svg>")
      nil
    rescue Claricle::Postsvg::Error
      nil
    rescue error_class => e
      raise unless e.backtrace.any? { |line| line.include?("/postscript/source/ast_builder.rb") }

      e.class
    end

    pending "Extend postscript fuzzing from the lexer to the parser and DSC (#{label}, #{error_class})"
    expect(failure).to be_nil
  end

  it "handles 1e400 { } repeat through the public error contract" do
    expect_parser_contract("1e400 { } repeat", FloatDomainError, "1e400 { } repeat")
  end

  it "handles 20,000 nested brace pairs through the public error contract" do
    source = ("{" * 20_000) + ("}" * 20_000)

    expect { Claricle::Postsvg.to_svg(source) }
      .to raise_error(Claricle::Postsvg::RecursionLimitError, /composite depth/)
  end

  %w[1e400 1e300 1e20].each do |size|
    it "rejects an unrepresentable array size of #{size}" do
      expect(expect_conversion("#{size} array", "array size")).to all(be_a(Claricle::Postsvg::RenderError))
    end
  end

  it "limits total array allocation across repeat iterations" do
    stub_const("Claricle::Postsvg::Renderer::MAX_OUTPUT_BYTES", 1024)
    expect(expect_conversion("2 { 64 array } repeat", "array boundary")).to all(be_a(String))
    expect(expect_conversion("3 { 64 array } repeat", "array budget")).to all(be_a(Claricle::Postsvg::SizeLimitError))
  end

  ["3 { /n 1 def } repeat", "3 { 10 dict begin end } repeat", "0 1 2 { /i exch def } for"].each do |body|
    it "preserves only the prior operand after #{body}" do
      visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
      visitor.visit_program(Eikogram::Postscript::Source.parse("42 #{body}"))
      expect(visitor.stack).to eq([42])
    end
  end

  [
    "0 1 199 { /i exch def 0 1 199 { /j exch def } for } for",
    "4 { 0 1 9999 { /i exch def } for } repeat",
  ].each do |loops|
    it "renders the same path after #{loops}" do
      drawing = "0 0 moveto 10 10 lineto stroke"
      expect(expect_conversion("#{loops} #{drawing}", "loop definitions")).to all(eq(Claricle::Postsvg.to_svg(drawing)))
    end
  end

  it "limits total string allocation across repeat iterations" do
    stub_const("Claricle::Postsvg::Renderer::MAX_OUTPUT_BYTES", 1024)
    expect(Claricle::Postsvg.to_svg("2 { 512 string } repeat")).to include("</svg>")
    expect(expect_conversion("3 { 512 string } repeat", "string budget"))
      .to all(be_a(Claricle::Postsvg::SizeLimitError))
  end

  it "limits a single show before decoding its bytes" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 1000)
    expect(Claricle::Postsvg.to_svg("0 0 moveto 1000 string show")).to include("</text>")
    expect { Claricle::Postsvg.to_svg("0 0 moveto 1001 string show") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, "execution limit exceeded")
  end

  it "counts bytes shown across repeat iterations" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 1000)
    expect(Claricle::Postsvg.to_svg("2 { 0 0 moveto 400 string show } repeat")).to include("</text>")
    expect { Claricle::Postsvg.to_svg("3 { 0 0 moveto 400 string show } repeat") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, "execution limit exceeded")
  end

  it "counts clip history copies against the shared procedure budget" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 600)
    clip = "gsave 0 0 moveto 1 1 lineto closepath clip"
    balanced = "2 { 20 { #{clip} grestore } repeat } repeat"
    nested = "2 { 20 { #{clip} } repeat } repeat"

    expect(expect_conversion(balanced, "restored clips")).to all(be_a(String))
    expect(expect_conversion(nested, "accumulated clips")).to all(be_a(Claricle::Postsvg::SizeLimitError))
  end

  it "preserves the selected font when a named size has no runtime operand" do
    source = "/sz 18 def /Times-Roman findfont sz scalefont setfont 10 10 moveto (Hi) show"
    expect(expect_conversion(source, "named font size"))
      .to all(include('font-family="Times-Roman"', 'font-size="0"', ">Hi</text>"))
  end

  it "enforces the production execution budget across nested repeats" do
    expect { Claricle::Postsvg.to_svg("10000 { 10000 { } repeat } repeat") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, "execution limit exceeded")
  end

  it "enforces the production operand limit before the execution budget" do
    expect { Claricle::Postsvg.to_svg("256 { 256 { 1 } repeat } repeat 1") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, "operand stack limit exceeded")
  end

  it "allows an early exit before the repeat limit" do
    expect(Claricle::Postsvg.to_svg("10001 { exit } repeat")).to include("</svg>")
  end

  it "bounds the operand stack during collection iteration" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_OPERANDS", 3)
    expect { Claricle::Postsvg.to_svg("(abcd) { } forall") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, /operand/)
  end

  it "rejects an exit outside a loop" do
    expect { Claricle::Postsvg.to_svg("exit") }.to raise_error(Claricle::Postsvg::RenderError, /exit/)
  end

  it "keeps exit local to the innermost loop" do
    svg = Claricle::Postsvg.to_svg("2 { { exit } loop 1 2 moveto stroke } repeat")
    expect(svg.scan("<path").size).to eq(2)
  end

  it "bounds nested procedure execution" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_RECURSION", 2)
    expect { Claricle::Postsvg.to_svg("{ { { 1 } exec } exec } exec") }
      .to raise_error(Claricle::Postsvg::RecursionLimitError)
  end

  it "bounds the runtime stack inside procedures" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_OPERANDS", 8)
    expect { Claricle::Postsvg.to_svg("9 { 1 } repeat") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, /operand/)
  end

  it "shares the execution budget across nested repeats" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 20)
    expect { Claricle::Postsvg.to_svg("5 { 5 { } repeat } repeat") }
      .to raise_error(Claricle::Postsvg::SizeLimitError, /execution/)
  end

  [
    "10001 { 1 0 rlineto } repeat",
    "1 1 10001 { pop 1 0 rlineto } for",
    "10001 -1 1 { pop 1 0 rlineto } for",
    "{ 1 0 rlineto } loop",
  ].each do |iteration|
    it "trims #{iteration} to 10,000 segments and continues rendering" do
      svg, recorded = expect_conversion("0 0 moveto #{iteration} stroke", "QA trim")
      expect(svg).to be_a(String)
      expect(svg.scan("<path").size).to eq(1)
      expect(svg.scan(" l 1 0").size).to eq(10_000)
      expect(recorded).to eq(svg)
    end
  end

  [
    "{ } loop",
    "10000 1 add { } repeat",
    "1 1 10001 { pop } for",
    "1 1 10001 { } for",
    "0 1 1e300 1e300 mul { pop } for",
    "65536 { 1 } repeat",
  ].each do |source|
    it "returns SVG after trimming #{source}" do
      expect(expect_conversion(source, "QA trim")).to all(eq(Claricle::Postsvg.to_svg("")))
    end
  end
end
