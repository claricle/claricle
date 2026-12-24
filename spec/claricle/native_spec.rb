# frozen_string_literal: true

require "tmpdir"

RSpec.describe "Claricle::Native hub conversion lane" do
  native = Claricle::Native
  fixtures = File.expand_path("../fixtures/convert", __dir__)
  svg_fixture = File.join(fixtures, "rect_and_line.svg")
  emf_fixture = File.join(fixtures, "rect_and_line.emf")
  eps_fixture = File.join(fixtures, "rect_and_line.eps")
  qr_fixture = File.join(fixtures, "qr.png")

  describe "the loader probe" do
    it "reports unavailable instead of raising when no hub library loads" do
      skip "a hub library is loadable in this process" if native.available?

      expect(native.formats).to be_nil
      expect(native.matrix).to be_nil
    end

    it "derives the format code table from the library's own listing" do
      skip "claricle-ffi hub library not loadable" unless native.available?

      expect(native.formats).to eq(%i[svg emf cgm pdf ps png dib qr])
      native.formats.each_with_index do |name, code|
        expect(native::FORMAT_CODES.fetch(name)).to eq(code)
      end
    end
  end

  describe "the conversion matrix" do
    before { skip "claricle-ffi hub library not loadable" unless native.available? }

    it "advertises the hub's pairs and never raster -> vector" do
      matrix = native.matrix

      expect(matrix[:png]).to eq(%i[dib qr])
      expect(matrix[:dib]).to eq(%i[png qr])
      expect(matrix[:qr]).to eq(%i[svg emf cgm pdf ps png dib])
      expect(matrix[:svg]).to include(:cgm, :pdf, :png, :dib, :qr)
      expect(matrix[:svg]).not_to include(:svg)
      expect(matrix[:png]).not_to include(:svg, :emf, :cgm, :pdf, :ps)
    end

    it "adds the hub targets to the registry's capability set" do
      registry = Claricle.const_get(:Registry)

      expect(registry.convert_targets_for(:svg)).to include(:cgm, :pdf, :png, :dib, :qr)
      expect(registry.convert_targets_for(:pdf)).to include(:svg, :png, :qr)
      expect(registry.convert_targets_for(:png)).to include(:dib, :qr)
      expect(Claricle.formats).to include(:cgm, :dib, :qr)
    end
  end

  describe "real conversions through the Fiddle path" do
    before { skip "claricle-ffi hub library not loadable" unless native.available? }

    it "converts SVG to PNG and DIB as a faithful vector -> raster pair" do
      image = Claricle::Image.from_path(svg_fixture)
      png = image.convert(to: :png)
      dib = image.convert(to: :dib)

      expect(png.content.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
      expect(png.lossiness).to eq("lossless")
      expect(png.source_format).to eq("svg")
      expect(png.target_format).to eq("png")
      expect(dib.content.byteslice(0, 4).unpack1("V")).to eq(40)
      expect(dib.lossiness).to eq("lossless")
    end

    it "converts EMF to PNG and DIB" do
      image = Claricle::Image.from_path(emf_fixture)

      expect(image.convert(to: :png).content.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
      expect(image.convert(to: :dib).lossiness).to eq("lossless")
    end

    it "treats an :eps source as the hub's PostScript lane" do
      image = Claricle::Image.from_path(eps_fixture)
      png = image.convert(to: :png)

      expect(png.content.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
      expect(png.lossiness).to eq("lossless")
    end

    it "converts PNG <-> DIB through the pixel surface" do
      png_bytes = Claricle::Image.from_path(svg_fixture).convert(to: :png).content
      png = Claricle::Image.from_content(png_bytes, format: :png)
      dib = png.convert(to: :dib)

      expect(dib.content.byteslice(0, 4).unpack1("V")).to eq(40)
      expect(dib.lossiness).to eq("lossless")
      back = Claricle::Image.from_content(dib.content, format: :dib).convert(to: :png)
      expect(back.content.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
    end

    it "converts QR bytes to and from the other formats" do
      qr_bytes = File.binread(qr_fixture)
      qr = Claricle::Image.from_content(qr_bytes, format: :qr)

      expect(qr.convert(to: :png).lossiness).to eq("lossless")
      expect(qr.convert(to: :dib).content.byteslice(0, 4).unpack1("V")).to eq(40)
      expect(qr.convert(to: :svg).content.lstrip).to start_with("<?xml")

      png = Claricle::Image.from_content(qr_bytes, format: :png)
      round_trip = png.convert(to: :qr)
      expect(round_trip.lossiness).to eq("lossless")
      expect(round_trip.content).to eq(qr_bytes)
    end

    it "raises ConversionError carrying the hub's loss report when a projection is loud" do
      image = Claricle::Image.from_path(svg_fixture)

      expect { image.convert(to: :cgm) }
        .to raise_error(Claricle::ConversionError, /cgm-lower-draw-field/)
    end

    it "keeps UnsupportedFormat for same-format and unsupported pairs" do
      image = Claricle::Image.from_path(svg_fixture)

      expect { image.convert(to: :svg) }
        .to raise_error(Claricle::UnsupportedFormat, "format :svg is not supported for convert to :svg")

      png = Claricle::Image.from_content("\x89PNG\r\n\x1A\n".b, format: :png)
      expect { png.convert(to: :svg) }
        .to raise_error(Claricle::UnsupportedFormat, "format :png is not supported for convert to :svg")
    end

    it "keeps the Ruby handler path for pairs it already covers" do
      image = Claricle::Image.from_path(svg_fixture)
      eps = image.convert(to: :eps)

      expect(eps.content).to start_with("%!PS-Adobe")
      expect(eps.content).to include("EPSF")
    end
  end

  describe "the CLI convert route" do
    before { skip "claricle-ffi hub library not loadable" unless native.available? }

    it "writes a hub conversion through Claricle.convert" do
      Dir.mktmpdir do |dir|
        source = File.join(dir, "rect.svg")
        File.binwrite(source, File.binread(svg_fixture))
        conversion = Claricle.convert(source, to: :png)

        expect(File.exist?(conversion.output_path)).to be(true)
        expect(File.binread(conversion.output_path).byteslice(0, 8))
          .to eq("\x89PNG\r\n\x1A\n".b)
      end
    end
  end
end
