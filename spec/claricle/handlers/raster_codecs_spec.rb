# frozen_string_literal: true

require "tmpdir"

# The eight raster codec hub formats: jpeg, webp, tiff, gif, bmp, avif, jxl
# and heic (claricle 0.4.12 / claricle-ffi 0.1.1). Detection is pure Ruby and
# always available; every other operation belongs to the native hub lane, so
# inspect and conform raise UnsupportedFormat and convert is advertised only
# when a hub library loads.
#
# The fixtures under spec/fixtures/codecs are real 1x1 images generated from
# a 1x1 white PNG with ImageMagick (JPEG, TIFF, GIF, BMP), cwebp
# (lossless WebP), avifenc, cjxl (bare codestream and container) and
# heif-enc. They are committed so conversion specs can feed real bytes to
# the hub codec lane without an encoder at test time.
RSpec.describe "Claricle raster codec handlers" do
  registry = Claricle.const_get(:Registry)
  handlers = Claricle.const_get(:Handlers)
  hub = Claricle::Native.available?
  fixture_dir = File.expand_path("../../fixtures/codecs", __dir__)

  formats = {
    jpeg: "one_pixel.jpg",
    webp: "one_pixel.webp",
    tiff: "one_pixel.tiff",
    gif: "one_pixel.gif",
    bmp: "one_pixel.bmp",
    avif: "one_pixel.avif",
    jxl: "one_pixel.jxl",
    heic: "one_pixel.heic"
  }

  handlers_by_format = {
    jpeg: :Jpeg, webp: :Webp, tiff: :Tiff, gif: :Gif,
    bmp: :Bmp, avif: :Avif, jxl: :Jxl, heic: :Heic
  }

  fixtures = formats.transform_values { |name| File.binread(File.join(fixture_dir, name)) }

  # A complete BMP file header plus a DIB header of `dib_size` zero bytes,
  # so individual near-miss mutations can change one field at a time.
  bmp_header = lambda do |dib_size: 40, pixel_offset: nil, reserved: "\x00\x00\x00\x00".b, bytes: nil|
    pixel_offset ||= 14 + dib_size
    header = "BM".b + [0, 0, pixel_offset, dib_size].pack("V4")
    header[6, 4] = reserved
    header << ("\x00".b * (dib_size - 4))
    bytes ? header.byteslice(0, bytes) : header
  end

  iso_ftyp = lambda do |major_brand, compatible = [], size: nil|
    body = "ftyp".b + major_brand.b + ("\x00".b * 4) + compatible.map(&:b).join
    [size || (body.bytesize + 4)].pack("N") + body
  end

  describe "detection" do
    formats.each do |format, name|
      it "detects #{format} (#{name}) from content and from a path" do
        expect(Claricle.detect(fixtures.fetch(format))).to eq(format)

        Dir.mktmpdir do |dir|
          path = File.join(dir, name)
          File.binwrite(path, fixtures.fetch(format))
          expect(Claricle::Image.from_path(path).format).to eq(format)
        end
      end

      it "answers #{format} from its handler's own probe" do
        klass = handlers.const_get(handlers_by_format.fetch(format))
        expect(klass.detect_format(fixtures.fetch(format))).to eq(format)
      end
    end

    it "detects the JPEG XL ISO-BMFF container as well as the bare codestream" do
      container = File.binread(File.join(fixture_dir, "one_pixel_container.jxl"))
      expect(Claricle.detect(container)).to eq(:jxl)
      expect(handlers.const_get(:Jxl).detect_format(container)).to eq(:jxl)
    end

    it "detects GIF87a as well as GIF89a" do
      expect(Claricle.detect("GIF87a".b)).to eq(:gif)
    end

    it "detects big-endian TIFF as well as little-endian" do
      expect(Claricle.detect("MM\x00*\x00\x00\x00\x08".b)).to eq(:tiff)
    end

    it "detects every BMP DIB header size the DIB handler knows" do
      [12, 40, 52, 56, 64, 108, 124].each do |dib_size|
        expect(Claricle.detect(bmp_header.call(dib_size: dib_size))).to eq(:bmp),
                                                                        "DIB header size #{dib_size}"
      end
    end

    it "detects an AVIF ftyp whose avif brand is only compatible" do
      expect(Claricle.detect(iso_ftyp.call("isom", %w[avif mif1]))).to eq(:avif)
    end

    it "prefers avif over heic when shared HEIF brands are present" do
      expect(Claricle.detect(iso_ftyp.call("mif1", %w[avif]))).to eq(:avif)
    end

    it "detects a bare ftyp box carrying the jxl brand" do
      expect(Claricle.detect(iso_ftyp.call("jxl ", ["jxl "]))).to eq(:jxl)
    end

    it "detects each AVIF and HEIC brand in the major slot" do
      %w[avif avis].each do |brand|
        expect(Claricle.detect(iso_ftyp.call(brand))).to eq(:avif), brand
      end
      %w[heic heix hevc hevx mif1 msf1 heim heis hevm hevs].each do |brand|
        expect(Claricle.detect(iso_ftyp.call(brand))).to eq(:heic), brand
      end
    end
  end

  describe "near misses" do
    near_misses = {
      jpeg: ["\xFF\xD8".b, "\xFF\xD8\x00".b, "\xFF".b],
      webp: ["RIFF".b, "WEBP".b, "RIFF\x00\x00\x00\x00WAVE".b,
             "RIFF\x00\x00\x00\x00WEBX".b, "RIFF\x00\x00WEBP".b],
      tiff: ["II*\x01".b, "MM\x00+".b, "II+\x00".b, "II*".b],
      gif: ["GIF88a".b, "GIF89".b, "GIF8".b],
      bmp: ["BM".b, "BM\x00\x00\x00\x00\x00\x00\x00\x00".b,
            "BMtruncated binary junk".b],
      avif: ["\x00\x00\x00\x18ftypisom\x00\x00\x00\x00isommp42".b,
             "\x00\x00\x00\x20ftypavif\x00\x00\x00\x00avifmif1".b,
             "\x00\x00\x00\x12ftypavif\x00\x00\x00\x00av".b,
             "\x00\x00\x00\x10ftyxavif\x00\x00\x00\x00".b],
      heic: ["\x00\x00\x00\x18ftypisom\x00\x00\x00\x00isommp42".b,
             "\x00\x00\x00\x20ftypheic\x00\x00\x00\x00mif1heic".b],
      jxl: ["\xFF\x0B".b, "\xFF".b,
            "\x00\x00\x00\x0CJXL \x0D\x0A\x87\x0B".b,
            "\x00\x00\x00\x10ftypjxlx\x00\x00\x00\x00".b,
            "\x00\x00\x00\x10ftypjxl\x00\x00\x00\x00\x00".b]
    }

    near_misses.each do |format, samples|
      it "declines #{format} near misses" do
        klass = handlers.const_get(handlers_by_format.fetch(format))
        samples.each do |bytes|
          expect(klass.detect_format(bytes)).to be_nil, "#{format} probe accepted #{bytes.inspect}"
          expect { Claricle.detect(bytes) }
            .to raise_error(Claricle::UnknownFormat),
                "#{format} near miss detected as something: #{bytes.inspect}"
        end
      end
    end

    it "declines BMP headers with a non-zero reserved field, unknown DIB size or short pixel offset" do
      expect { Claricle.detect(bmp_header.call(reserved: "\x01\x00\x00\x00".b)) }
        .to raise_error(Claricle::UnknownFormat)
      expect { Claricle.detect(bmp_header.call(dib_size: 20)) }
        .to raise_error(Claricle::UnknownFormat)
      expect { Claricle.detect(bmp_header.call(pixel_offset: 10)) }
        .to raise_error(Claricle::UnknownFormat)
      expect { Claricle.detect(bmp_header.call(bytes: 16)) }
        .to raise_error(Claricle::UnknownFormat)
    end

    it "declines a JPEG XL ftyp whose brand lacks the trailing space" do
      # "jxl\0" is not the four-byte "jxl " brand.
      expect(handlers.const_get(:Jxl).detect_format(iso_ftyp.call("jxl\x00"))).to be_nil
    end

    it "declines a truncated AVIF ftyp box" do
      expect(handlers.const_get(:Avif).detect_format(iso_ftyp.call("avif").byteslice(0, 12)))
        .to be_nil
    end
  end

  describe "capabilities and boundaries" do
    formats.each_key do |format|
      it "reports convert only through the hub and no profiles for #{format}" do
        expect(registry.capabilities_for(format)).to eq(hub ? %i[convert] : [])
        expect(registry.profiles_for(format)).to eq([])
        expect(registry.handler_for(format)).to be(handlers.const_get(handlers_by_format.fetch(format)))
      end

      it "raises UnsupportedFormat for #{format} inspect and conform" do
        image = Claricle::Image.from_content(fixtures.fetch(format), format: format)

        expect { image.inspection }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{format} is not supported for inspect")
        expect { image.conformance_report }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{format} is not supported for conform")
      end

      it "lists #{format} in Registry.formats only when the hub library loads" do
        if hub
          expect(registry.formats).to include(format)
        else
          expect(registry.formats).not_to include(format)
        end
      end

      it "refuses #{format} to itself as UnsupportedFormat" do
        image = Claricle::Image.from_content(fixtures.fetch(format), format: format)

        expect { image.convert(to: format) }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{format} is not supported for convert to :#{format}")
      end
    end
  end
end
