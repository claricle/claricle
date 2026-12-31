# frozen_string_literal: true

require "spec_helper"

RSpec.describe "PsVisitor arithmetic behavior" do
  def evaluate(ps_body)
    program = Eikogram::Ps::Source.parse("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{ps_body}\nshowpage\n")
    builder = Claricle::Postsvg::SvgBuilder.new
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: builder)
    visitor.visit_program(program)
    visitor
  end

  ["/f {f} def f", "/f {g} def /g {f} def f"].each do |source|
    it "bounds recursion for #{source}" do
      expect { Claricle::Postsvg.to_svg(source) }
        .to raise_error(Claricle::Postsvg::RecursionLimitError, /recursion limit/)
    end
  end

  it "add computes a + b" do
    expect(evaluate("3 4 add").stack.last).to eq(7)
  end

  it "sub computes a - b" do
    expect(evaluate("10 3 sub").stack.last).to eq(7)
  end

  it "mul computes a * b" do
    expect(evaluate("6 7 mul").stack.last).to eq(42)
  end

  it "div computes a / b" do
    expect(evaluate("10 4 div").stack.last).to eq(2.5)
  end

  it "idiv truncates to integer" do
    expect(evaluate("10 3 idiv").stack.last).to eq(3)
  end

  it "mod returns the remainder" do
    expect(evaluate("10 3 mod").stack.last).to eq(1)
  end

  it "neg flips sign" do
    expect(evaluate("5 neg").stack.last).to eq(-5)
  end

  it "abs returns absolute value" do
    expect(evaluate("-5 abs").stack.last).to eq(5)
  end

  it "sqrt returns the square root" do
    expect(evaluate("16 sqrt").stack.last).to eq(4.0)
  end

  it "exp rejects a non-real result before pushing it onto the runtime stack" do
    expect { evaluate("-8 0.5 exp") }.to raise_error(Claricle::Postsvg::RenderError, "exp requires a real result")
  end

  {
    "-8 2 exp" => 64.0,
    "-8 3 exp" => -512.0,
    "-8 -1 exp" => -0.125,
    "4 0.5 exp" => 2.0,
    "0 2 exp" => 0.0,
  }.each do |source, result|
    it "exp preserves the real result of #{source}" do
      expect(evaluate(source).stack.last).to eq(result)
    end
  end

  it "div by zero raises RenderError" do
    expect { evaluate("10 0 div") }.to raise_error(Claricle::Postsvg::RenderError)
  end

  it "chained ops: 1 2 add 3 mul = 9" do
    expect(evaluate("1 2 add 3 mul").stack.last).to eq(9)
  end
end

RSpec.describe "PsVisitor boolean behavior" do
  def evaluate(ps_body)
    program = Eikogram::Ps::Source.parse("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{ps_body}\n")
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(program)
    visitor
  end

  it "eq pushes true for equal numbers" do
    expect(evaluate("3 3 eq").stack.last).to be true
    expect(evaluate("3 4 eq").stack.last).to be false
  end

  it "gt / lt / ge / le compare numerically" do
    expect(evaluate("5 3 gt").stack.last).to be true
    expect(evaluate("3 5 lt").stack.last).to be true
    expect(evaluate("5 5 ge").stack.last).to be true
    expect(evaluate("5 5 le").stack.last).to be true
    expect(evaluate("3 5 ge").stack.last).to be false
  end
end

RSpec.describe "PsVisitor control flow behavior" do
  def evaluate(ps_body)
    program = Eikogram::Ps::Source.parse("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{ps_body}\n")
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(program)
    visitor
  end

  # PS +if+ consumes the condition. To verify the body runs, leave
  # something distinct on the stack from inside the body.
  it "if executes body when condition is truthy" do
    v = evaluate("true { 42 } if")
    expect(v.stack.last).to eq(42)
  end

  it "if does not execute body when condition is false" do
    v = evaluate("false { 42 } if")
    expect(v.stack).to be_empty
  end

  it "ifelse takes the correct branch" do
    expect(evaluate("true { 1 } { 2 } ifelse").stack.last).to eq(1)
    expect(evaluate("false { 1 } { 2 } ifelse").stack.last).to eq(2)
  end

  it "repeat runs body N times" do
    v = evaluate("0 5 { 1 add } repeat")
    expect(v.stack.last).to eq(5)
  end

  it "for pushes the loop counter" do
    v = evaluate("1 1 3 { } for")
    # Loop pushed 1, 2, 3 in order.
    expect(v.stack.last(3)).to eq([1.0, 2.0, 3.0])
  end
end

RSpec.describe "PsVisitor dictionary behavior" do
  def evaluate(ps_body)
    program = Eikogram::Ps::Source.parse("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{ps_body}\n")
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(program)
    visitor
  end

  it "def and load round-trip a value" do
    v = evaluate("/foo 42 def /foo load")
    # Stored value is a Number wrapper; visitor pushes it as-is.
    expect(v.stack.last).to be_a(Eikogram::Ps::Model::Literals::Number)
    expect(v.stack.last.value).to eq(42)
  end

  it "def stores a computed runtime value and consumes only its operands" do
    visitor = evaluate("99 /n 1 2 add def currentdict")
    expect(visitor.stack).to eq([99, { "n" => 3 }])
  end

  it "renders every repeat iteration for a count defined by arithmetic" do
    svg = Claricle::Postsvg.to_svg("/n 1 2 add def 0 0 moveto n { 5 5 rlineto } repeat stroke")
    expect(svg).to include('d="M 0 0 l 5 5 l 5 5 l 5 5"')
  end

  it "reports Level 2 through the standard feature guard" do
    visitor = evaluate("/languagelevel where { pop languagelevel } { 1 } ifelse")
    expect(visitor.stack).to eq([2])
    expect(visitor.ledger).to be_empty
  end

  it "returns only false for an absent name" do
    expect(evaluate("/missing where").stack).to eq([false])
  end

  it "finds a supported system operator" do
    visitor = evaluate("/moveto where")
    expect(visitor.stack.last).to be(true)
    expect(visitor.stack[-2]).to have_key("moveto")
  end

  %w[rectclip rectfill rectstroke].each do |operator|
    it "returns false for /#{operator} where when the operator is dropped" do
      expect(evaluate("/#{operator} where").stack).to eq([false])
    end
  end

  it "uses the path fallback when a program checks for rectclip" do
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(<<~PS)
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      /rectclip where
        { pop 0 0 50 50 rectclip }
        { newpath 0 0 moveto 50 0 lineto 50 50 lineto 0 50 lineto closepath clip }
      ifelse
      newpath 0 0 moveto 90 90 lineto stroke
    PS

    expect(svg).to include('<clipPath id="clip1"><path d="M 0 0 L 50 0 L 50 50 L 0 50 Z" /></clipPath>')
    expect(svg).to match(/<path d="M 0 0 L 90 90"[^>]*clip-path="url\(#clip1\)"/)
    expect(ledger).to be_empty
  end

  it "uses the path fallback when a program checks for rectclip" do
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(<<~PS)
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      /rectclip where
        { pop 0 0 50 50 rectclip }
        { newpath 0 0 moveto 50 0 lineto 50 50 lineto 0 50 lineto closepath clip }
      ifelse
      newpath 0 0 moveto 90 90 lineto stroke
    PS

    expect(svg).to include('<clipPath id="clip1"><path d="M 0 0 L 50 0 L 50 50 L 0 50 Z" /></clipPath>')
    expect(svg).to match(/<path d="M 0 0 L 90 90"[^>]*clip-path="url\(#clip1\)"/)
    expect(ledger).to be_empty
  end

  it "returns the innermost dictionary containing the name" do
    visitor = evaluate("/x 1 def 1 dict begin /x 2 def /x where")
    expect(visitor.stack.last).to be(true)
    expect(visitor.stack[-2]["x"].value).to eq(2)
  end

  it "finds an outer dictionary and restores lookup after end" do
    visitor = evaluate("/x 1 def 1 dict begin /y 2 def /x where pop end /y where")
    expect(visitor.stack.last).to be(false)
    expect(visitor.stack[-2]["x"].value).to eq(1)
  end

  it "currentdict returns the active dict" do
    v = evaluate("/x 5 def currentdict")
    expect(v.stack.last).to be_a(Hash)
    expect(v.stack.last.key?("x")).to be true
  end

  it "countdictstack reflects nested begins" do
    v = evaluate("/a 1 def 1 dict begin /b 2 def countdictstack")
    expect(v.stack.last).to eq(2)
  end
end

RSpec.describe "PsVisitor container behavior" do
  def evaluate(ps_body)
    program = Eikogram::Ps::Source.parse("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{ps_body}\n")
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(program)
    visitor
  end

  it "fills a runtime array in stack order" do
    expect(evaluate("99 10 20 2 array astore").stack).to eq([99, [10, 20]])
  end

  it "allocates a large runtime array initialized with nulls" do
    expect(evaluate("100000 array").stack.last).to eq(Array.new(100_000))
  end

  it "renders paths after allocating a large runtime array" do
    svg = Claricle::Postsvg.to_svg("100000 array pop 0 0 moveto 1 1 lineto stroke")
    expect(svg).to include('d="M 0 0 L 1 1"')
  end

  it "rejects negative array sizes" do
    expect { evaluate("-1 array") }.to raise_error(Eikogram::Ps::RenderError, "array: invalid size")
  end

  it "concatenates a runtime matrix inside a bound procedure" do
    visitor = evaluate("/cm { 6 array astore concat } bind def 1 0 0 1 10 20 cm")
    expect(visitor.graphics.current.ctm.apply_point(0, 0)).to eq(x: 10, y: 20)
  end

  it "length works on strings and arrays" do
    expect(evaluate("(hello) length").stack.last).to eq(5)
    expect(evaluate("[1 2 3] length").stack.last).to eq(3)
  end

  it "search returns true on match" do
    v = evaluate("(hello world) (world) search")
    expect(v.stack.last).to be true
  end

  it "string creates a zero-filled buffer" do
    v = evaluate("5 string")
    expect(v.stack.last.length).to eq(5)
  end
end

RSpec.describe "PsVisitor font behavior" do
  def evaluate(ps_body)
    program = Eikogram::Ps::Source.parse("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{ps_body}\n")
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: Claricle::Postsvg::SvgBuilder.new)
    visitor.visit_program(program)
    visitor
  end

  it "findfont + scalefont + setfont updates graphics state" do
    v = evaluate("/Helvetica findfont 18 scalefont setfont")
    expect(v.graphics.current.font_name).to eq("Helvetica")
    expect(v.graphics.current.font_size).to eq(18.0)
  end
end
