# frozen_string_literal: true

require "spec_helper"

# eikogram-ps keeps body DSC comments (%%Page:, %%Trailer, ...) in
# Model::Program#body as Model::Program::DSCMarker records so that it can
# serialize them back losslessly. They are comments: the renderer must walk
# past them instead of dispatching them.
RSpec.describe "Body DSC markers" do # rubocop:disable RSpec/DescribeClass
  let(:marked) do
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      %%Page: 1 1
      newpath 10 10 moveto 90 90 lineto stroke
      %%Page: 2 2
      newpath 10 90 moveto 90 10 lineto stroke
      %%Trailer
      showpage
      %%EOF
    PS
  end
  let(:marker_classes) do
    [Eikogram::Ps::Model::Program::Page,
     Eikogram::Ps::Model::Program::Section]
  end

  def visitor_for(source)
    builder = Claricle::Postsvg::SvgBuilder.new
    visitor = Claricle::Postsvg::Visitors::PsVisitor.new(builder: builder)
    [visitor, Eikogram::Ps::Source.parse(source)]
  end

  it "parses Page and Section body comments into DSC markers" do
    program = Eikogram::Ps::Source.parse(marked)
    markers = program.body.grep(Eikogram::Ps::Model::Program::DSCMarker)

    expect(markers.map(&:class)).to match_array(marker_classes)
  end

  it "converts a program whose body carries DSC comments" do
    svg = Claricle::Postsvg.to_svg(marked)

    expect(svg).to include("M 10 10 L 90 90")
    expect(svg).to include("M 10 90 L 90 10")
  end

  it "renders marker nodes as if they were not there" do
    plain = marked.lines.reject { |line| line.start_with?("%%Page:", "%%Trailer") }.join

    expect(Claricle::Postsvg.to_svg(marked)).to eq(Claricle::Postsvg.to_svg(plain))
  end

  it "ignores markers without touching the operand stack" do
    visitor, program = visitor_for(marked)
    visitor.visit_program(program)

    expect(visitor.stack).to be_empty
  end

  it "does not charge a skipped marker against the step budget" do
    stub_const("Claricle::Postsvg::Visitors::PsVisitor::MAX_STEPS", 1)
    visitor, program = visitor_for("1 {\n%%Page: 1 1\n} exec")

    expect { visitor.visit_program(program) }.not_to raise_error
  end

  it "still recognizes the font dictionary copy idiom around a body comment" do
    body = <<~PS
      /Times-Roman findfont dup length dict begin
        {
      %%BeginFont: Times-Roman
        1 index /FID ne {def} {pop pop} ifelse } forall
        /Encoding ISOLatin1Encoding def
      currentdict end /NewF exch definefont pop
      /NewF findfont 14 scalefont setfont 1 2 moveto <E9> show
    PS
    program = Eikogram::Ps::Source.parse(body)
    copy_body = program.body.find do |node|
      node.is_a?(Eikogram::Ps::Model::Literals::Procedure) &&
        node.body.any?(Eikogram::Ps::Model::Program::DSCMarker)
    end

    expect(copy_body).not_to be_nil
    expect(Claricle::Postsvg.to_svg(body)).to include(">é</text>")
  end
end
