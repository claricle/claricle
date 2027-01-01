# frozen_string_literal: true

require "tmpdir"

RSpec.describe "Claricle::Native hub conversion lane" do
  native = Claricle::Native
  fixtures = File.expand_path("../fixtures/convert", __dir__)
  svg_fixture = File.join(fixtures, "rect_and_line.svg")
  emf_fixture = File.join(fixtures, "rect_and_line.emf")
  eps_fixture = File.join(fixtures, "rect_and_line.eps")
  qr_fixture = File.join(fixtures, "qr.png")
  inspect_fixtures = File.expand_path("../fixtures/inspect", __dir__)

  describe "native PDF responses" do
    let(:library) { instance_double(Claricle::Native.const_get(:Library), matrix: { ps: [:pdf], svg: [:pdf] }) }
    let(:image) { Claricle::Image.from_path(eps_fixture) }

    before { allow(native).to receive(:library).and_return(library) }

    it "treats a parse loss anywhere in a projection failure as a decode error" do
      source = Claricle::Image.from_path(File.join(inspect_fixtures, "lex_error.ps"))
      entries = [{ "code" => "no-pages" }, { "code" => "parse", "detail" => "unterminated string" }]
      error = native::CallError.new(native::STATUS_PROJECTION, { "loss" => entries }, "projection failed")
      allow(library).to receive(:convert).and_raise(error)

      expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, "unterminated string") { |e|
        expect(e.cause).to equal(error)
      }
    end

    it "refuses a serialized page when the native report includes a parse error" do
      entries = [{ "code" => "parse", "detail" => "invalid token" }]
      allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => entries }])

      expect { image.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, "invalid token")
    end

    it "maps the hub's unsupported status back to the caller's EPS format" do
      error = native::CallError.new(native::STATUS_UNSUPPORTED, nil, "unsupported")
      allow(library).to receive(:convert).and_raise(error)

      expect { image.convert(to: :pdf) }
        .to raise_error(Claricle::UnsupportedFormat, "format :eps is not supported for convert to :pdf")
    end

    it "keeps the native decode failure as the cause of a public decode error" do
      error = native::CallError.new(native::STATUS_DECODE, { "class" => "DecodeError" }, "unterminated string")
      allow(library).to receive(:convert).and_raise(error)

      expect { image.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, error.message) { |e|
        expect(e.cause).to equal(error)
      }
    end

    it "rejects a zeroed EPS range before calling the decoder" do
      wrapped = Claricle::Image.from_path(File.join(inspect_fixtures, "zeroed_wrapper.eps"))
      expect { wrapped.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, /postscript range/)
    end

    {
      "} { showpage" => /stray.*\}/,
      "showpage { { } % }" => /unterminated.*\{/,
      "% note\f}\nshowpage" => "stray PostScript '}' at byte 12",
      "% note\f{\nshowpage" => "unterminated PostScript procedure '{'"
    }.each do |body, diagnostic|
      it "rejects #{body.inspect} before PDF projection even with a page" do
        source = Claricle::Image.from_content("%!PS\n#{body}\n")
        expect(library).not_to receive(:convert)
        expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, diagnostic)
      end
    end

    it "ignores comments and literal data inside balanced procedures" do
      program = "%!PS\n% }\r/f { { (a % (b) \\) {) } <~(%!!~> } def\nshowpage\n"
      allow(library).to receive(:convert).with(program, from: :ps, to: :pdf).and_return(["%PDF".b, { "loss" => [] }])

      expect(Claricle::Image.from_content(program).convert(to: :pdf).loss).to eq([])
    end

    {
      "%%BeginBinary: 3\r\n" => "\x00\xFF}\n%%EndBinary\n".b,
      "%%BeginData: 3 Binary Bytes\n" => "\x00\xFF}\n%%EndData\n".b,
      "%%BeginData: 2 ASCII Lines\r" => "%%EndData\r\n}\r%%EndData\r",
      "%%BeginData: 1\n" => "}\n%%EndData\n"
    }.each do |declaration, data|
      it "passes #{declaration.strip} and its opaque payload unchanged to the decoder" do
        program = "%!PS-Adobe-3.0 EPSF-3.0\n#{declaration}#{data}showpage\n".b
        allow(library).to receive(:convert).with(program, from: :ps, to: :pdf).and_return(["%PDF".b, { "loss" => [] }])

        expect(Claricle::Image.from_content(program).convert(to: :pdf).loss).to eq([])
      end
    end

    [
      "%%BeginBinary: 1\n{\n%%EndBinary\n",
      "%%BeginData: 1 Bytes\r\n{\r\n%%EndData\r\n",
      "%%BeginData: 1 Lines\n{\n%%EndData\n",
      "showpage %%BeginBinary: 1\n"
    ].each do |body|
      it "still detects a stray brace after #{body.lines.first.strip}" do
        program = "%!PS\n#{body}"
        expect(library).not_to receive(:convert)
        expect { Claricle::Image.from_content("#{program}}").convert(to: :pdf) }
          .to raise_error(Claricle::DecodeError, /stray.*byte #{program.bytesize}\z/)
      end
    end

    it "cannot close an EPS procedure with a brace beyond the declared section" do
      program = "%!PS-Adobe-3.0 EPSF-3.0\r{"
      header = "\xC5\xD0\xD3\xC6".b + [32, program.bytesize].pack("V2")
      wrapped = header.ljust(32, "\xFF".b) + program + "}".b

      expect { Claricle::Image.from_content(wrapped).convert(to: :pdf) }
        .to raise_error(Claricle::DecodeError, /unterminated/)
    end

    it "passes only the declared program through the PS lane" do
      program = File.binread(eps_fixture)
      header = "\xC5\xD0\xD3\xC6".b + [32, program.bytesize].pack("V2")
      wrapped = header.ljust(32, "\xFF".b) + program + "\xFF}".b
      allow(library).to receive(:convert).with(program, from: :ps, to: :pdf).and_return(["%PDF".b, { "loss" => [] }])

      result = Claricle::Image.from_content(wrapped).convert(to: :pdf)
      expect(result.loss).to eq([])
      expect(result.lossiness).to eq("lossless")
    end

    it "writes a faithful PDF with an empty loss list that survives JSON" do
      allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => [] }])

      Dir.mktmpdir do |dir|
        result = Claricle.convert(eps_fixture, output: File.join(dir, "out.pdf"), to: :pdf)
        expect(File.binread(result.output_path)).to eq(result.content)
        expect(result.lossiness).to eq("lossless")
        expect(result.loss).to eq([])
        expect(result.class.from_json(result.to_json).loss).to eq([])
      end
    end

    it "preserves the native entries in order through a JSON round trip" do
      entries = [{ "code" => "text-style", "detail" => "weight" },
                 { "code" => "text-style", "detail" => "spacing" }]
      allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => entries }])

      result = Claricle::Image.from_path(svg_fixture).convert(to: :pdf)
      expect(result.lossiness).to eq("lossy")
      expect(result.loss).to eq(entries)
      expect(result.class.from_json(result.to_json).loss).to eq(entries)
    end

    it "leaves loss unknown when the hub body has no report" do
      allow(library).to receive(:convert).and_return(["%PDF".b, {}])

      result = image.convert(to: :pdf)
      expect(result.lossiness).to eq("unknown")
      expect(result.loss).to be_nil
    end

    it "reports no loss entries on a projection failure whose body has no report" do
      error = native::CallError.new(native::STATUS_PROJECTION, nil, "projection failed")
      allow(library).to receive(:convert).and_raise(error)

      expect { image.convert(to: :pdf) }.to raise_error(Claricle::ProjectionError) { |e| expect(e.loss).to be_nil }
    end

    it "fails a lossy projection with the ordered entries and returns no bytes" do
      entries = [{ "code" => "operator-unsupported", "detail" => "image" },
                 { "code" => "operator-unsupported", "detail" => "shfill" }]
      error = native::CallError.new(native::STATUS_PROJECTION, { "loss" => entries }, "projection failed")
      allow(library).to receive(:convert).and_raise(error)

      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.pdf")
        expect { Claricle.convert(eps_fixture, output: output, to: :pdf) }
          .to raise_error(Claricle::ProjectionError) { |e| expect(e.loss).to eq(entries) }
        expect(File).not_to exist(output)
      end
    end
  end

  describe "the loader probe" do
    it "reports unavailable instead of raising when no hub library loads" do
      skip "a hub library is loadable in this process" if native.available?

      expect(native.formats).to be_nil
      expect(native.matrix).to be_nil
    end

    # The wire table claricle-ffi 0.1.1 (claricle 0.4.12) speaks: the
    # original vector/raster formats, WMF (source-only, claricle 0.4.5),
    # then the eight raster codec formats.
    it "documents the seventeen-format wire table" do
      expect(native::FORMAT_CODES).to eq(
        svg: 0, emf: 1, cgm: 2, pdf: 3, ps: 4, png: 5, dib: 6, qr: 7, wmf: 8,
        jpeg: 9, webp: 10, tiff: 11, gif: 12, bmp: 13, avif: 14, jxl: 15, heic: 16
      )
    end

    it "derives the format code table from the library's own listing" do
      skip "claricle-ffi hub library not loadable" unless native.available?

      native.formats.each_with_index do |name, code|
        expect(native::FORMAT_CODES.fetch(name)).to eq(code)
      end
      # An older library lists a prefix of the wire table: eight before
      # WMF, nine after it, all seventeen once the codec lane is present.
      expect(native::FORMAT_CODES.keys.first(native.formats.size)).to eq(native.formats)
    end
  end

  describe "the conversion matrix" do
    before { skip "claricle-ffi hub library not loadable" unless native.available? }

    codec_formats = %i[jpeg webp tiff gif bmp avif jxl heic]

    it "advertises the hub's pairs and never same-format or wmf as a target" do
      matrix = native.matrix

      expect(matrix[:png]).to include(:dib, :qr)
      expect(matrix[:dib]).to include(:png, :qr)
      expect(matrix[:qr]).to include(:svg, :emf, :cgm, :pdf, :ps, :png, :dib)
      expect(matrix[:svg]).to include(:cgm, :pdf, :png, :dib, :qr)
      matrix.each do |from, targets|
        expect(targets).not_to include(from), "#{from} must not convert to itself"
        expect(targets).not_to include(:wmf), "wmf is source-only: nothing targets it"
      end
    end

    it "carries the raster codec lane when the native library carries it" do
      matrix = native.matrix
      missing = codec_formats.reject { |format| matrix.key?(format) }
      if missing.any?
        skip "installed claricle-ffi library predates the raster codec lane (missing " \
             "#{missing.join(", ")}); eikogram-svg 0.14.12+ / claricle-ffi 0.1.1+ supplies it"
      end

      expect(native.formats).to include(*codec_formats)
      codec_formats.each do |format|
        expect(matrix[format]).to include(:png, :dib, :qr)
        expect(matrix[format]).not_to include(:wmf, format)
      end
      expect(matrix[:svg]).to include(*codec_formats)
      expect(matrix[:png]).to include(*codec_formats)
      expect(matrix[:qr]).to include(*codec_formats)
    end

    it "adds the hub targets to the registry's capability set" do
      registry = Claricle.const_get(:Registry)

      expect(registry.convert_targets_for(:svg)).to include(:cgm, :pdf, :png, :dib, :qr)
      expect(registry.convert_targets_for(:pdf)).to include(:svg, :png, :qr)
      expect(registry.convert_targets_for(:png)).to include(:dib, :qr)
      expect(Claricle.formats).to include(:cgm, :dib, :qr, *codec_formats)
    end
  end

  describe "real conversions through the Fiddle path" do
    before { skip "claricle-ffi hub library not loadable" unless native.available? }

    %w[lone_percent.ps mixed_endings.ps offset.eps utf8_title.eps].each do |file|
      it "renders the pageless #{file} as one implicit page, not a malformed program" do
        require "eikogram-pdf"

        source = Claricle::Image.from_path(File.join(inspect_fixtures, file))
        result = source.convert(to: :pdf)

        expect(result.lossiness).to eq("lossless")
        expect(result.loss).to eq([])
        expect(Eikogram::Pdf.parse(result.content).pages.count).to eq(1)
      end
    end

    {
      "inspect/no_box.ps" => "page-bbox-defaulted",
      "inspect/float_domain.ps" => "operator-unsupported",
      "inspect/no_end_comments.ps" => "operator-unsupported",
      "ps2svg/prog.ps" => "operator-unsupported",
      "ps2eps/img.ps" => "operator-unsupported",
      "ps2svg/new_tests/01_paths.ps" => "operator-unsupported",
      "canonical/emf/poi-vector_image.emf" => "shape-approximated",
      "canonical/emf/poi-63327.emf" => "text-style"
    }.each do |fixture, code|
      # The hub reports a serialized but lossy projection as success with
      # its ordered loss entries; the gem surfaces those on the
      # Conversion. A valid program must stay on that path with its
      # entries readable, never be reported as undecodable.
      it "keeps the valid #{fixture} off the decode path with its #{code} entry" do
        source = Claricle::Image.from_path(File.expand_path("../fixtures/#{fixture}", __dir__))
        result = source.convert(to: :pdf)

        expect(result.lossiness).to eq("lossy")
        expect(result.loss).to include(include("code" => code, "detail" => a_kind_of(String)))
        expect(result.content).to start_with("%PDF-")
      end
    end

    it "returns a readable PDF with an empty loss list for a faithful EPS" do
      require "eikogram-pdf"

      result = Claricle::Image.from_path(eps_fixture).convert(to: :pdf)
      expect(result.lossiness).to eq("lossless")
      expect(result.loss).to eq([])
      expect(Eikogram::Pdf.parse(result.content).pages.count).to be_positive
    end

    %w[lex_error.ps syntax_error.ps unmatched_brace.ps].each do |file|
      it "reports a decode error converting #{file} to PDF" do
        source = Claricle::Image.from_path(File.join(inspect_fixtures, file))
        expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError)
      end
    end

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
      expect { png.convert(to: :wmf) }
        .to raise_error(Claricle::UnsupportedFormat, "format :png is not supported for convert to :wmf")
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
