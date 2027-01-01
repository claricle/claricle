# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "eikogram-pdf"
require_relative "../../support/cgm_builder"

# The hub's side of CGM: detection through the handler's own probe, and
# conversion through the public API.
RSpec.describe "Claricle CGM handler" do
  registry = Claricle.const_get(:Registry)
  fixtures = File.expand_path("../../fixtures/cgm", __dir__)

  describe "detection" do
    def two_byte_reads(octets)
      io = StringIO.new(octets)
      def io.readpartial(limit) = super([limit, 2].min)
      io
    end

    it "detects every committed binary CGM fixture, from bytes and from a path" do
      Dir[File.join(fixtures, "*.cgm")].each do |path|
        expect(Claricle.detect(File.binread(path))).to eq(:cgm), path
        expect(Claricle::Image.from_path(path).format).to eq(:cgm), path
      end
    end

    it "detects a CGM read from an IO" do
      File.open(File.join(fixtures, "lines.cgm"), "rb") do |io|
        expect(Claricle.detect(io)).to eq(:cgm)
      end
    end

    it "does not take a BEGIN METAFILE header followed by anything but METAFILE VERSION for a CGM" do
      octets = CgmBuilder.new.element(0, 1, CgmBuilder.string("x")).element(4, 1, CgmBuilder.points([0, 0])).bytes

      expect { Claricle.detect(octets) }.to raise_error(Claricle::UnknownFormat)
      expect { Claricle.detect(two_byte_reads(octets)) }.to raise_error(Claricle::UnknownFormat)
    end

    it "waits for the version header even when the short-form name needs padding" do
      begin_metafile = CgmBuilder.new.element(0, 1, CgmBuilder.string("ab")).bytes
      version = CgmBuilder.new.element(1, 1, CgmBuilder.int(1)).bytes
      io = two_byte_reads(begin_metafile + version)

      expect(Claricle.detect(io)).to eq(:cgm)
      expect(io.pos).to eq(begin_metafile.bytesize + 2)
    end

    it "requires METAFILE VERSION after a long-form name" do
      start = CgmBuilder.new.element(0, 1, CgmBuilder.string("x" * 30)).bytes
      invalid = start + CgmBuilder.new.element(4, 1, CgmBuilder.points([0, 0])).bytes

      expect { Claricle.detect(invalid) }.to raise_error(Claricle::UnknownFormat)
      expect { Claricle.detect(two_byte_reads(invalid)) }.to raise_error(Claricle::UnknownFormat)
      expect(Claricle.detect(CgmBuilder.metafile("x" * 30))).to eq(:cgm)
    end

    it "follows continuation words and padding through the final long-form partition" do
      start = [0x003F, 0x8003, "\x05ab", 3, "cde"].pack("nna3xna3x")
      version = CgmBuilder.new.element(1, 1, CgmBuilder.int(1)).bytes
      io = two_byte_reads(start + version)

      expect(Claricle.detect(io)).to eq(:cgm)
      expect(io.pos).to eq(start.bytesize + 2)
      expect { Claricle.detect(start + [0x4020].pack("n")) }.to raise_error(Claricle::UnknownFormat)
    end

    it "rejects truncated headers, partitions and version words" do
      start = CgmBuilder.new.element(0, 1, CgmBuilder.string("x" * 30)).bytes
      [start[0, 2], start[0, 3], start[0...-1], start, "#{start}\x10", [0x0020].pack("n")].each do |prefix|
        expect { Claricle.detect(prefix) }.to raise_error(Claricle::UnknownFormat)
        expect { Claricle.detect(two_byte_reads(prefix)) }.to raise_error(Claricle::UnknownFormat)
      end
    end

    it "leaves every other format's detection alone" do
      expect(Claricle.detect(File.binread(File.expand_path("../../fixtures/detector/valid.emf", __dir__))))
        .to eq(:emf)
    end
  end

  describe "registry" do
    it "lists CGM alongside the other Ruby formats" do
      expect(Claricle.formats).to include(:cgm)
    end

    it "offers only PDF when the PDF output engine is unavailable" do
      allow(Claricle::Native).to receive(:library).and_return(nil)
      expect(registry.capabilities_for(:cgm)).to eq(%i[inspect conform convert])
      expect(registry.handler_for(:cgm).convert_targets).to eq([:pdf])
      expect(registry.convert_targets_for(:cgm)).to eq([:pdf])
    end

    it "offers each PDF output independently, even without a direct CGM engine" do
      allow(Claricle::Native).to receive(:library).and_return(double("PDF engine", matrix: { pdf: %i[png ps] }))
      expect(registry.convert_targets_for(:cgm)).to eq(%i[pdf png])
    end

    it "adds other native targets after the PDF routes when available" do
      targets = registry.convert_targets_for(:cgm)
      if Claricle::Native.available?
        expect(targets).to include(:pdf, :svg, :emf, :ps, :eps, :png, :dib, :qr)
        expect(targets.first).to eq(:pdf)
        expect(targets).not_to include(:cgm, :wmf)
      else
        expect(targets).to eq([:pdf])
      end
    end
  end

  describe "Claricle.convert" do
    around do |example|
      Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
    end

    def copy_fixture(name)
      File.binwrite(name, File.binread(File.join(File.expand_path("../../fixtures/cgm", __dir__), name)))
    end

    it "writes the PDF next to the source and reports the conversion" do
      copy_fixture("lines.cgm")
      conversion = Claricle.convert("lines.cgm", to: :pdf)

      expect(conversion.source_format).to eq("cgm")
      expect(conversion.target_format).to eq("pdf")
      expect(conversion.output_path).to eq("./lines.pdf").or eq("lines.pdf")
      expect(File.binread("lines.pdf")).to eq(Claricle::Cgmpdf.to_pdf(File.binread("lines.cgm")).pdf)
      expect(Eikogram::Pdf.parse(File.binread("lines.pdf")).pages.first.media_box).to eq([0, 0, 200, 100])
    end

    it "calls a conversion that skipped elements lossy, and one that skipped none unknown" do
      copy_fixture("arcs.cgm")
      copy_fixture("circles.cgm")

      expect(Claricle.convert("arcs.cgm", to: :pdf).lossiness).to eq("lossy")
      expect(Claricle.convert("circles.cgm", to: :pdf).lossiness).to eq("unknown")
    end

    %i[svg png].each do |target|
      it "passes the rendered PDF to the #{target} engine and preserves the original source and loss" do
        copy_fixture("arcs.cgm")
        pdf = Claricle::Cgmpdf.to_pdf(File.binread("arcs.cgm")).pdf
        engine = double("PDF engine", matrix: { pdf: [target] })
        allow(Claricle::Native).to receive(:library).and_return(engine)
        expect(engine).to receive(:convert).with(pdf, from: :pdf, to: target)
                                           .and_return(["output".b, { "loss" => [] }])

        conversion = Claricle.convert("arcs.cgm", to: target)
        expect(conversion.source_path).to eq("arcs.cgm")
        expect(conversion.source_format).to eq("cgm")
        expect(conversion.target_format).to eq(target.to_s)
        expect(conversion.lossiness).to eq("lossy")
        expect(File.binread(conversion.output_path)).to eq("output")
      end

      it "converts a CGM to #{target} with the installed PDF engine or refuses an unavailable target" do
        copy_fixture("lines.cgm")

        if Claricle::Native.available?
          expect(registry.convert_targets_for(:pdf)).to include(target)
          conversion = Claricle.convert("lines.cgm", to: target)
          expect(Claricle.detect(File.binread(conversion.output_path))).to eq(target)
        else
          expect { Claricle.convert("lines.cgm", to: target) }.to raise_error(Claricle::UnsupportedFormat)
        end
      end
    end

    it "reports a PDF engine failure without writing an intermediate PDF or a partial PNG" do
      copy_fixture("text.cgm")
      engine = double("PDF engine", matrix: { pdf: [:png] })
      allow(Claricle::Native).to receive(:library).and_return(engine)
      expect(engine).to receive(:convert).with(start_with("%PDF-"), from: :pdf, to: :png)
                                         .and_raise(Claricle::ConversionError, "cannot rasterize text")

      expect { Claricle.convert("text.cgm", to: :png) }
        .to raise_error(Claricle::ConversionError, "cannot rasterize text")
      expect(Dir.children(".")).to eq(["text.cgm"])
    end

    it "refuses EPS without the native hub" do
      skip "the native hub provides the EPS target" if Claricle::Native.available?

      copy_fixture("lines.cgm")

      expect { Claricle.convert("lines.cgm", to: :eps) }.to raise_error(Claricle::UnsupportedFormat)
    end

    it "reaches EPS through the native hub's ps target when available" do
      skip "claricle-ffi hub library not loadable" unless Claricle::Native.available?

      File.binwrite("rect.cgm", File.binread(File.expand_path("../../fixtures/convert/sample.cgm", __dir__)))

      conversion = Claricle.convert("rect.cgm", to: :eps)
      expect(conversion.target_format).to eq("eps")
      expect(Claricle.detect(conversion.content)).to eq(:eps)
    end

    it "raises a ConversionError for a CGM with no picture" do
      File.binwrite("empty.cgm", CgmBuilder.new.element(0, 1, CgmBuilder.string("e"))
                                           .element(1, 1, CgmBuilder.int(1)).element(0, 2).bytes)

      expect { Claricle.convert("empty.cgm", to: :pdf) }.to raise_error(Claricle::ConversionError, /no picture/)
    end
  end
end
