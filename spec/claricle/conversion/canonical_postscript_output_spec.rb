# frozen_string_literal: true

require "spec_helper"

# The PS/EPS the hub writes must be the same bytes for the same input: no
# %%CreationDate that moves with the clock (SOURCE_DATE_EPOCH or not), and a
# %%Creator that does not name the version of the serializer that wrote it.
# eikogram-svg's spec/support/matchers.rb stripped both lines before
# comparing fixtures because they used to differ between runs and releases.
RSpec.describe "canonical PS/EPS output" do
  let(:fixtures) { File.join(__dir__, "..", "..", "fixtures", "convert") }
  let(:creator_line) { "%%Creator: #{Claricle::Postsvg::CREATOR}\n" }

  def handler_for(format)
    name = { svg: :Svg, emf: :Metafile, eps: :Postscript, ps: :Postscript }.fetch(format)
    Claricle.const_get(:Handlers).const_get(name).new
  end

  def convert(source, target)
    image = Claricle::Image.from_path(File.join(fixtures, "rect_and_line.#{source}"))
    handler_for(source).convert(image, to: target).content.b
  end

  def with_source_date_epoch(value)
    had_key = ENV.key?("SOURCE_DATE_EPOCH")
    previous = ENV.fetch("SOURCE_DATE_EPOCH", nil)
    ENV["SOURCE_DATE_EPOCH"] = value
    yield
  ensure
    had_key ? ENV["SOURCE_DATE_EPOCH"] = previous : ENV.delete("SOURCE_DATE_EPOCH")
  end

  [%i[svg eps], %i[svg ps], %i[emf eps], %i[emf ps], %i[ps eps], %i[eps ps]].each do |source, target|
    context "when converting #{source} to #{target}" do
      it "gives byte-identical output for the same input" do
        expect(convert(source, target)).to eq(convert(source, target))
      end

      it "gives the same bytes with SOURCE_DATE_EPOCH set" do
        plain = convert(source, target)
        dated = with_source_date_epoch("1700000000") { convert(source, target) }

        expect(dated).to eq(plain)
      end

      it "writes no %%CreationDate and a %%Creator without a version" do
        output = convert(source, target)

        expect(output).not_to include("%%CreationDate")
        expect(output.lines.grep(/\A%%Creator:/)).to eq([creator_line])
      end
    end
  end

  # The serializer's own default names its version; a release of
  # eikogram-postscript must not change the hub's bytes.
  it "does not change when the serializer's default creator does" do
    before = convert(:svg, :eps)
    stub_const("Eikogram::Postscript::Serializer::DEFAULT_CREATOR", "Eikogram::Postscript 9.9.9")

    expect(convert(:svg, :eps)).to eq(before)
  end

  it "still honours a caller's own creator" do
    svg = File.read(File.join(fixtures, "rect_and_line.svg"))

    expect(Claricle::Postsvg.to_ps(svg, creator: "Someone Else").lines[1])
      .to eq("%%Creator: Someone Else\n")
  end
end
