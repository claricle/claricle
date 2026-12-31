# frozen_string_literal: true

require "spec_helper"
require "digest"
require "zlib"

# svgpng is optional. With its platform gem installed, run outside Bundler:
# ruby -Ilib -S rspec spec/claricle/postsvg/text_to_path_equivalence_spec.rb --tag svgpng_native
RSpec.describe "Text to path raster equivalence", :svgpng_native do # rubocop:disable RSpec/DescribeClass
  let(:font_bytes) { File.binread(fixture_path("fonts/postsvg-test.ttf")) }
  let(:font_family) { "Postsvg Test" }
  let(:provider) { { font_family => font_bytes }.method(:fetch) }
  let(:source) { read_fixture("text/equivalence.ps") }

  before do
    begin
      require "svgpng"
      require "svgpng/native"
    rescue LoadError => e
      skip "svgpng native comparison unavailable: #{e.message}"
    end

    begin
      Svgpng::Native.load
    rescue Svgpng::UnsupportedPlatformError => e
      skip "svgpng native comparison unavailable: #{e.message}"
    end
  end

  def svg_pair
    text = Claricle::Postsvg.to_svg(source, font_provider: provider)
    paths = Claricle::Postsvg.to_svg(source, text: :path, font_provider: provider)
    expect(text).to include("<text")
    expect(paths).to include("<path")
    expect(paths).not_to include("<text")
    [text, paths]
  end

  def rasterize(svg, fonts: {})
    result = Svgpng.render(svg, profile: {}, fonts: fonts, fallback_fonts: [])
    expect(result.warnings).to be_empty
    expect([result.width, result.height]).to eq([100, 80])
    result
  end

  # svgpng's deterministic encoder writes non-interlaced RGBA8 with filter NONE.
  # Assert that contract explicitly instead of silently misreading another format.
  def png_pixels(result)
    png = result.png_bytes
    expect(png.byteslice(0, 8)).to eq("\x89PNG\r\n\x1a\n".b)
    expect(png.byteslice(12, 4)).to eq("IHDR")
    expect(png.byteslice(16, 13).unpack("NNC5")).to eq([100, 80, 8, 6, 0, 0, 0])
    compressed = +"".b
    offset = 8
    while offset < png.bytesize
      length = png.byteslice(offset, 4).unpack1("N")
      compressed << png.byteslice(offset + 8, length) if png.byteslice(offset + 4, 4) == "IDAT"
      offset += length + 12
    end
    rows = Zlib::Inflate.inflate(compressed).bytes.each_slice((result.width * 4) + 1).to_a
    expect(rows.size).to eq(result.height)
    expect(rows.map(&:size).uniq).to eq([(result.width * 4) + 1])
    expect(rows.map(&:shift).uniq).to eq([0])
    rows.flatten.each_slice(4).to_a
  end

  def ink_bounds(pixels, width)
    ink = pixels.each_index.select { |index| pixels[index].last.positive? }
    expect(ink).not_to be_empty
    xs = ink.map { |index| index % width }
    ys = ink.map { |index| index / width }
    [xs.min, ys.min, xs.max, ys.max]
  end

  it "matches every RGBA channel within 32/255 and has identical nonempty ink bounds" do
    expect(Digest::SHA256.hexdigest(font_bytes))
      .to eq("5c850124214427a25385cbda7b732b69352f82db75cc7e979934adda580ff4a8")
    text, paths = svg_pair
    face = Svgpng::FontFace.new(bytes: font_bytes, source_id: "postsvg-test.ttf")
    direct = png_pixels(rasterize(text, fonts: { font_family => [face] }))
    outlined = png_pixels(rasterize(paths))

    # Quadratic text and cubic paths quantize edge coverage differently: permit
    # 32/255 per channel (12.6%), never an average or a mismatch percentage.
    # Fully opaque coverage must still match exactly, as must all ink bounds.
    differences = direct.flatten.zip(outlined.flatten).map { |a, b| (a - b).abs }
    expect(differences.max).to be <= 32
    expect(outlined.map { |pixel| pixel.last == 255 }).to eq(direct.map { |pixel| pixel.last == 255 })
    expect(ink_bounds(direct, 100)).to eq([10, 25, 38, 64])
    expect(ink_bounds(outlined, 100)).to eq(ink_bounds(direct, 100))
  end
end
