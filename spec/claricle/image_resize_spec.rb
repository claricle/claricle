# frozen_string_literal: true

require "leptris"
require "eikogram/svg"

RSpec.describe "Claricle.image_resize" do
  root = File.expand_path("../..", __dir__)
  png_path = File.join(root, "spec", "fixtures", "inspect", "valid.png")

  # A real XML element (Leptris, the parser eikogram-svg uses), not a
  # double: ImageResize writes its viewBox through `[]=`.
  def svg_element(name = "svg", attributes = {})
    xmlns = name == "svg" ? %( xmlns="http://www.w3.org/2000/svg") : ""
    attrs = attributes.map { |key, value| %( #{key}="#{value}") }.join
    Leptris::XML.parse("<#{name}#{xmlns}#{attrs}/>").root
  end

  it "aliases Eikogram::Svg::ImageResize" do
    expect(Claricle::ImageResize).to equal(Eikogram::Svg::ImageResize)
  end

  it "sizes an element and sets its viewBox with the two-pixel border" do
    img = svg_element("svg", "width" => "10", "height" => "5")

    expect(Claricle.image_resize(img, png_path, 4, 100)).to eq([8, 4])
    expect(img["viewBox"]).to eq("0 0 12 7")
  end

  it "caps the width after the height, as the algorithm does" do
    img = svg_element("svg", "width" => "10", "height" => "5")

    expect(Claricle.image_resize(img, png_path, 100, 4)).to eq([4, 2])
  end

  it "fills a missing dimension from the image file's detected size" do
    img = svg_element("svg", "width" => "8")

    expect(Claricle.image_resize(img, png_path, 100, 100)).to eq([8, 6])
    expect(img["viewBox"]).to be_nil
  end

  it "resolves percentage dimensions against the detected image size" do
    img = svg_element("svg", "width" => "50%", "height" => "50%")

    expect(Claricle.image_resize(img, png_path, 100, 100)).to eq([2, 1])
    expect(img["viewBox"]).to eq("0 0 4 3")
  end

  it "leaves a non-svg element without a viewBox" do
    img = svg_element("rect", "width" => "10", "height" => "5")

    expect(Claricle.image_resize(img, png_path, 4, 100)).to eq([8, 4])
    expect(img["viewBox"]).to be_nil
  end

  it "delegates to the same algorithm as ImageResize.new.call" do
    first = svg_element("svg", "width" => "10", "height" => "5")
    second = svg_element("svg", "width" => "10", "height" => "5")

    expect(Claricle.image_resize(first, png_path, 4, 100))
      .to eq(Claricle::ImageResize.new.call(second, png_path, 4, 100))
    expect(first["viewBox"]).to eq(second["viewBox"])
  end
end
