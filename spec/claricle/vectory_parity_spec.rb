# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "eikogram/svg"
require "eikogram/svg/png_options"
require "leptris"
require_relative "../support/asciidoctor_probe"

# Pins the Vectory 0.13.7 parity mapping documented in
# docs/migration-from-vectory.adoc. Every object here is real: the
# constants and methods are the ones a migrating caller reaches for, and
# the behaviours are run against real fixtures.
RSpec.describe "Vectory 0.13.7 parity" do
  root = File.expand_path("../..", __dir__)
  valid_svg = File.join(root, "spec", "fixtures", "conform", "valid.svg")
  migration_doc = File.join(root, "docs", "migration-from-vectory.adoc")

  def run_cli(*argv)
    previous = $stdout
    $stdout = StringIO.new
    error = StringIO.new
    code = Claricle::Cli::Runner.run(argv, output: error)
    [code, $stdout.string, error.string]
  ensure
    $stdout = previous
  end

  describe "the documented public surface" do
    it "exposes Claricle::Publish with Vectory's constants and entry points" do
      expect(Claricle::Publish::SVG_PROFILE).to eq(:base)
      expect(Claricle::Publish::PNG_PROFILE).to eq("strict")
      expect(Claricle::Publish::TARGETS).to eq(html: %i[svg], print: %i[eps png])
      expect(Claricle::Publish::INPUTS).to eq(%i[emf ps eps svg])

      expect(Claricle::Publish).to respond_to(:call)
      expect(Claricle::Publish.instance_method(:initialize).arity).to eq(4)
      expect(Claricle::Publish.instance_method(:call).arity).to eq(1)
      expect(Claricle::Publish.method(:call).parameters.map(&:last))
        .to eq(%i[input_path out_dir targets fonts fallback_fonts])
    end

    it "keeps Claricle::ImageResize as an alias of Eikogram::Svg::ImageResize" do
      expect(Claricle::ImageResize).to equal(Eikogram::Svg::ImageResize)
      expect(Claricle::ImageResize::BORDER_WIDTH).to eq(2)
    end

    it "exposes Claricle.image_resize with the Vectory signature" do
      expect(Claricle).to respond_to(:image_resize)
      expect(Claricle.method(:image_resize).parameters.map(&:last))
        .to eq(%i[img path maxheight maxwidth])
    end

    it "exposes the Vectory error classes under Claricle" do
      expect(Claricle::InvalidFormatError).to be < Claricle::Error
      expect(Claricle::ConformanceUnavailable).to be < Claricle::Error
      error = Claricle::InvalidFormatError.new(:png, %i[emf ps eps svg])
      expect(error.message).to eq("Invalid format 'png'. Supported formats: emf, ps, eps, svg")
    end

    it "keeps the conversion entry points that replaced Vectory.convert" do
      expect(Claricle).to respond_to(:convert)
      expect(Claricle).to respond_to(:convert_batch)
      expect(Claricle::Image.instance_method(:convert).parameters.map(&:last)).to eq([:to])
      expect(Claricle.method(:convert).parameters.map(&:last)).to include(:png_options)
      expect(Claricle.method(:convert_batch).parameters.map(&:last)).to include(:png_options)
      expect(Claricle::Backends::Emf).to respond_to(:from_content)
      expect(Claricle::Backends::Eps).to respond_to(:from_content)
      expect(Claricle::Backends::Ps).to respond_to(:from_content)
      expect(Claricle::Backends::Svg).to respond_to(:from_content)
    end

    it "keeps the SVG model, renderer and validator homes in Eikogram::Svg" do
      expect(Eikogram::Svg).to respond_to(:image_resize)
      expect(Eikogram::Svg).to respond_to(:validate_file)
      expect(Eikogram::Svg).to respond_to(:validate)
      expect(Eikogram::Svg::Svg.instance_method(:to_png).parameters.map(&:last))
        .to eq(%i[fonts fallback_fonts font_manifest profile])
      expect(Eikogram::Svg::Svg.instance_method(:to_pdf).parameters.map(&:last))
        .to eq([:fonts])
      %i[Svg Emf Eps Ps Pdf Png Datauri Vector Image ImageResize PngOptions
         PngRenderer FontManifest Publish SvgInputPolicy].each do |name|
        expect { Eikogram::Svg.const_get(name) }.not_to raise_error
      end
      expect(Eikogram::Svg::PngOptions).to respond_to(:new)
      expect(Eikogram::Svg::FontManifest).to respond_to(:load)
    end

    it "documents the mapping and links it from the README" do
      expect(File.file?(migration_doc)).to be(true)
      doc = File.read(migration_doc)
      %w[Claricle::Publish Claricle::Asciidoctor Claricle.image_resize
         Eikogram::Svg::Svg Eikogram::Svg::FontManifest claricle/asciidoctor
         vectory-conformance].each do |token|
        expect(doc).to include(token)
      end
      expect(doc).to include("0.13.7", "0.3.15", "0.14.12")
      expect(File.read(File.join(root, "README.adoc")))
        .to include("docs/migration-from-vectory.adoc")
    end
  end

  describe "image_resize delegation" do
    it "runs the same algorithm through the Claricle module method" do
      element = Leptris::XML.parse(
        %(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="5"/>)
      ).root

      result = Claricle.image_resize(element, valid_svg, 4, 100)

      expect(result).to eq([8, 4])
      expect(element["viewBox"]).to eq("0 0 12 7")
    end
  end

  describe "Publish smoke" do
    it "publishes an SVG figure through the Ruby API and the CLI" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(valid_svg, input)
        out = File.join(dir, "out")

        receipt = Claricle::Publish.call(input, out_dir: out, targets: [:html])

        expect(receipt["outputs"].first["conformance"]["status"]).to eq("pass")
        expect(JSON.parse(File.read(File.join(out, "receipt.json")))).to eq(receipt)

        code, stdout, stderr = run_cli("publish", input, "--targets", "html",
                                       "--out", File.join(dir, "cli"), "--json")
        expect([code, stderr]).to eq([0, ""])
        expect(JSON.parse(stdout)).to eq(
          JSON.parse(File.read(File.join(dir, "cli", "receipt.json")))
        )
      end
    end
  end

  describe "the CLI parity surface" do
    it "lists publish and the convert PNG options in help" do
      expect(Claricle::Cli.all_commands.keys).to include("convert", "publish")

      code, convert_help, = run_cli("help", "convert")
      expect(code).to eq(0)
      ["-f, [--to=TO]", "-o, [--output=OUTPUT]", "[--width=WIDTH]",
       "[--height=HEIGHT]", "[--scale=SCALE]", "[--background=BACKGROUND]",
       "[--font=FONT]", "[--fallback-font=FALLBACK_FONT]",
       "[--font-manifest=FONT_MANIFEST]"].each do |option|
        expect(convert_help).to include(option)
      end

      code, publish_help, = run_cli("help", "publish")
      expect(code).to eq(0)
      ["--targets", "--out", "--json"].each do |option|
        expect(publish_help).to include(option)
      end
    end

    it "rejects PNG options for a non-PNG target with exit 4" do
      Dir.mktmpdir do |dir|
        code, _, stderr = run_cli("convert", valid_svg, "--to", "eps",
                                  "--output", File.join(dir, "out.eps"),
                                  "--width", "40")

        expect(code).to eq(4)
        expect(stderr).to include("Font and render-profile options require PNG output")
        expect(File.exist?(File.join(dir, "out.eps"))).to be(false)
      end
    end
  end

  describe "PNG options smoke" do
    it "renders a PNG at the requested size through Claricle.convert" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.png")
        conversion = Claricle.convert(valid_svg, to: :png, output: output,
                                                 png_options: { width: "32", height: "24" })

        png = Eikogram::Svg::Png.new(File.binread(output))
        expect([png.width.to_i, png.height.to_i]).to eq([32, 24])
        expect(conversion.lossiness).to eq("lossless")
      end
    end

    it "uses Eikogram::Svg::PngOptions keywords for the renderer" do
      keywords = Eikogram::Svg::PngOptions.new(
        { format: "png", "width" => "32", "height" => "24", "background" => "#ffffff" }
      ).keywords

      expect(keywords).to eq(
        profile: { width: 32, height: 24, background: "#ffffff" },
        fonts: {}, fallback_fonts: []
      )
    end
  end

  describe "Asciidoctor smoke" do
    it "registers Claricle::Asciidoctor::Treeprocessor and publishes an image" do
      skip "asciidoctor gem is not installed in this environment" unless AsciidoctorProbe.available?

      results = AsciidoctorProbe.results
      expect(results["register"]["treeprocessor"]).to eq("Claricle::Asciidoctor::Treeprocessor")
      expect(results["register"]["claricle_groups"]).to eq(1)
      expect(results["register"]["backends"]).to eq(
        "html5" => "html", "pdf" => "print", "docx" => "print"
      )
      expect(results["html_all_formats"]["blocks"].first["target"])
        .to eq("claricle/figure.svg/html/figure.svg")
      expect(results["html_all_formats"]["blocks"].first["legacy_receipt"])
        .to eq(results["html_all_formats"]["blocks"].first["receipt"])
    end
  end
end
