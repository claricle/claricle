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

  describe "PostScript to PDF" do
    let(:library) { instance_double(Claricle::Native.const_get(:Library), matrix: { ps: [:pdf] }) }
    let(:image) { Claricle::Image.from_path(eps_fixture) }

    before { allow(native).to receive(:library).and_return(library) }

    { "lex_error.ps" => "parse", "syntax_error.ps" => "no-pages",
      "unmatched_brace.ps" => "no-pages" }.each do |file, code|
      it "raises a decode error for #{file} even when the hub reports #{code}" do
        source = Claricle::Image.from_path(File.join(inspect_fixtures, file))
        payload = { "loss" => [{ "code" => code, "detail" => "failed" }] }
        error = native::CallError.new(native::STATUS_PROJECTION, payload, "projection failed")
        allow(library).to receive(:convert).and_raise(error)

        expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError) { |e|
          expect(e.cause).to equal(error)
        }
      end
    end

    it "keeps a valid pageless program with braces in comments and strings a projection failure" do
      program = "%!PS\n% }\n(}) pop\n{ 1 } pop\n"
      source = Claricle::Image.from_content(program, format: :ps)
      payload = { "loss" => [{ "code" => "no-pages" }] }
      error = native::CallError.new(native::STATUS_PROJECTION, payload, "projection failed")
      allow(library).to receive(:convert).and_raise(error)

      expect { source.convert(to: :pdf) }.to raise_error(Claricle::ProjectionError) { |e|
        expect(e.loss).to eq(payload.fetch("loss"))
        expect(e.cause).to equal(error)
      }
    end

    it "rejects an unfinished procedure even when the hub serialized a page" do
      source = Claricle::Image.from_content("%!PS\nshowpage {\n", format: :ps)
      allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => [] }])

      expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, /unterminated PostScript procedure/)
    end

    {
      "showpage }" => /closing brace/, "showpage >" => /`>`/, "showpage )" => /`\)`/,
      "(open" => /unterminated PostScript string/, "<0g>" => /hex string/,
      "<~abc" => /base-85/
    }.each do |tail, message|
      it "rejects the malformed delimiter in #{tail.inspect} after a serialized page" do
        source = Claricle::Image.from_content("%!PS\n#{tail}\n", format: :ps)
        allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => [] }])

        expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, message)
      end
    end

    it "leaves inline data after currentfile to the hub" do
      program = "%!PS\n2 2 8 [2 0 0 2 0 0] currentfile /ASCII85Decode filter image\n>_#'^~>\n} { (\nshowpage\n"
      source = Claricle::Image.from_content(program, format: :ps)
      entries = [{ "code" => "operator-unsupported", "detail" => "currentfile" }]
      error = native::CallError.new(native::STATUS_PROJECTION, { "loss" => entries }, "projection failed")
      allow(library).to receive(:convert).and_raise(error)

      expect { source.convert(to: :pdf) }.to raise_error(Claricle::ProjectionError) { |e|
        expect(e.loss).to eq(entries)
      }
    end

    {
      "a stray brace before currentfile" => "%!PS\n}\ncurrentfile pop\n",
      "a literal /currentfile" => "%!PS\n/currentfile pop }\n",
      "a longer name" => "%!PS\n/mycurrentfile pop currentfilex }\n"
    }.each do |label, program|
      it "still rejects #{label}" do
        source = Claricle::Image.from_content(program, format: :ps)
        allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => [] }])

        expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError, /closing brace/)
      end
    end

    it "keeps a faithful PDF when only comments and strings hold unmatched delimiters" do
      program = "%!PS\n% } >\n(}\\) (nested) >) pop\n<< /A <41 42> /B <~87cURD]i~> >> pop\n{ 1 } pop\nshowpage\n"
      source = Claricle::Image.from_content(program, format: :ps)
      allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => [] }])

      result = source.convert(to: :pdf)
      expect(result.content).to eq("%PDF".b)
      expect(result.loss).to eq([])
    end

    it "decides a malformed program without a time bound, so a timeout cannot let it through" do
      allow(Timeout).to receive(:timeout).and_raise(Timeout::Error)
      source = Claricle::Image.from_content("%!PS\nshowpage {\n", format: :ps)
      allow(library).to receive(:convert).and_return(["%PDF".b, { "loss" => [] }])

      expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError)
      expect(Timeout).not_to have_received(:timeout)
    end

    it "keeps a malformed program a decode error when the hub reports projection loss under a timeout" do
      allow(Timeout).to receive(:timeout).and_raise(Timeout::Error)
      source = Claricle::Image.from_content("%!PS\n}\n", format: :ps)
      error = native::CallError.new(native::STATUS_PROJECTION, { "loss" => [{ "code" => "no-pages" }] }, "failed")
      allow(library).to receive(:convert).and_raise(error)

      expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError)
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

    it "passes only the declared program through the PS lane" do
      program = File.binread(eps_fixture)
      header = "\xC5\xD0\xD3\xC6".b + [32, program.bytesize].pack("V2")
      wrapped = header.ljust(32, "\xFF".b) + program + "\xFF".b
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

    it "reports no loss entries, rather than an empty list, when the hub body has no report" do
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

    ["}", "{", ">"].each do |delimiter|
      it "rejects a stray #{delimiter} after a complete page" do
        program = "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 10 10\nshowpage #{delimiter}\n"
        source = Claricle::Image.from_content(program)
        expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError)
      end
    end

    it "reports a stray closing brace even after an unsupported drawing operator" do
      program = "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 10 10\n0 0 10 10 rectfill }\n"
      source = Claricle::Image.from_content(program)
      expect { source.convert(to: :pdf) }.to raise_error(Claricle::DecodeError)
    end

    %w[lone_percent.ps mixed_endings.ps offset.eps utf8_title.eps].each do |file|
      it "distinguishes the pageless #{file} from a malformed program" do
        source = Claricle::Image.from_path(File.join(inspect_fixtures, file))
        expect { source.convert(to: :pdf) }.to raise_error(Claricle::ProjectionError) { |error|
          expect(error.loss).to eq(error.cause.payload.fetch("loss"))
          expect(error.loss).to include(include("code" => "no-pages"))
        }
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
      # The hub is faithful-or-loud: it answers any loss as a projection
      # failure, never lossy bytes. A valid program must stay on that path
      # with its entries readable, never be reported as undecodable.
      it "keeps the valid #{fixture} off the decode path with its #{code} entry" do
        source = Claricle::Image.from_path(File.expand_path("../fixtures/#{fixture}", __dir__))
        expect { source.convert(to: :pdf) }.to raise_error(Claricle::ProjectionError) { |error|
          expect(error.loss).to eq(error.cause.payload.fetch("loss"))
          expect(error.loss).to include(include("code" => code, "detail" => a_kind_of(String)))
        }
      end
    end

    it "keeps inline ASCII85 image data off the decode path" do
      program = "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 10 10\n0 0 moveto 10 10 lineto stroke\n" \
                "gsave 10 10 scale\n2 2 8 [2 0 0 2 0 0] currentfile /ASCII85Decode filter image\n" \
                ">_#'^~>\ngrestore\nshowpage\n"
      source = Claricle::Image.from_content(program)
      expect { source.convert(to: :pdf) }.to raise_error(Claricle::ProjectionError) { |error|
        expect(error.loss).to include(include("code" => "operator-unsupported", "detail" => /currentfile/))
      }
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
