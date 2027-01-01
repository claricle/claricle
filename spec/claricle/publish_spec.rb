# frozen_string_literal: true

require "digest/sha2"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe Claricle::Publish do
  def fixture(relative)
    File.expand_path(File.join("../fixtures", relative), __dir__)
  end

  def receipt_in(dir, name = "receipt.json")
    JSON.parse(File.read(File.join(dir, name)))
  end

  describe "constants" do
    it "fixes the profiles, targets and inputs Vectory published" do
      expect(described_class::SVG_PROFILE).to eq(:base)
      expect(described_class::PNG_PROFILE).to eq("strict")
      expect(described_class::TARGETS).to eq(html: %i[svg], print: %i[eps png])
      expect(described_class::INPUTS).to eq(%i[emf ps eps svg])
    end
  end

  describe ".new" do
    it "takes (input_path, out_dir, fonts, fallback_fonts) and call(targets)" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        out = File.join(dir, "out")

        receipt = described_class.new(input, out, {}, []).call([:html])

        expect(receipt["input"]).to eq(input)
        expect(receipt["outputs"].map { |o| o["format"] }).to eq(["svg"])
        expect(receipt_in(out)).to eq(receipt)
      end
    end
  end

  describe ".call with an SVG input" do
    it "publishes the default html and print targets and writes the receipt" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        out = File.join(dir, "out")

        receipt = described_class.call(input, out_dir: out)

        expect(receipt.keys).to eq(%w[input outputs])
        expect(receipt["input"]).to eq(input)
        expect(receipt["outputs"].map { |o| o["format"] }).to eq(%w[svg eps png])
        expect(receipt["outputs"].map { |o| o["path"] })
          .to eq(%w[figure.svg figure.eps figure.png].map { |name| File.join(out, name) })
        receipt["outputs"].each do |output|
          expect(File.binread(output["path"])).not_to be_empty
          expect(output["sha256"]).to eq(Digest::SHA256.file(output["path"]).hexdigest)
        end
        expect(receipt_in(out)).to eq(receipt)
        expect(File.read(File.join(out, "receipt.json"))).to eq(JSON.pretty_generate(receipt))
      end
    end

    it "records the svg, png and eps conformance verdicts in Vectory's shape" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        receipt = described_class.call(input, out_dir: File.join(dir, "out"))
        svg, eps, png = receipt["outputs"]

        expect(svg["conformance"]).to eq(
          "profile" => "base", "validator_version" => Eikogram::Svg::VERSION,
          "status" => "pass", "findings_count" => 0
        )
        expect(png["conformance"]).to eq(
          "profile" => "strict", "validator_version" => Eikopixel::Png::VERSION,
          "status" => "pass", "findings_count" => 0
        )
        expect(eps["conformance"]).to eq(
          "status" => "unchecked",
          "reason" => "no EPS/PS conformance basis exists (claricle D22)"
        )
      end
    end

    it "publishes one target only when asked" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        out = File.join(dir, "out")

        receipt = described_class.call(input, out_dir: out, targets: [:html])

        expect(receipt["outputs"].map { |o| o["format"] }).to eq(["svg"])
        expect(File.exist?(File.join(out, "figure.png"))).to be(false)
      end
    end

    it "records a conformance failure instead of raising" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("convert/rect_and_line.svg"), input)
        receipt = described_class.call(input, out_dir: File.join(dir, "out"), targets: [:html])

        verdict = receipt["outputs"].first["conformance"]
        expect(verdict["status"]).to eq("fail")
        expect(verdict["findings_count"]).to be > 0
      end
    end
  end

  describe ".call with an EPS input" do
    it "copies the EPS input and renders the PNG via the SVG leg" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.eps")
        FileUtils.cp(fixture("convert/rect_and_line.eps"), input)
        out = File.join(dir, "out")

        receipt = described_class.call(input, out_dir: out, targets: [:print])

        expect(receipt["outputs"].map { |o| o["format"] }).to eq(%w[eps png])
        expect(File.binread(File.join(out, "figure.eps"))).to eq(File.binread(input))
        expect(receipt["outputs"].last["conformance"]["status"]).to eq("pass")
      end
    end
  end

  describe ".call across input formats" do
    {
      "emf" => ["convert/rect_and_line.emf", %w[fail pass]],
      "ps" => ["convert/rect_and_line.ps", %w[pass pass]],
      "eps" => ["convert/rect_and_line.eps", %w[pass pass]],
      "svg" => ["conform/valid.svg", %w[pass pass]]
    }.each do |format, (source, (svg_status, png_status))|
      it "publishes a #{format.upcase} input to svg, eps and png" do
        Dir.mktmpdir do |dir|
          input = File.join(dir, "figure.#{format}")
          FileUtils.cp(fixture(source), input)
          out = File.join(dir, "out")

          receipt = described_class.call(input, out_dir: out)

          expect(receipt["outputs"].map { |o| o["format"] }).to eq(%w[svg eps png])
          expect(receipt["outputs"][0]["conformance"]["status"]).to eq(svg_status)
          expect(receipt["outputs"][2]["conformance"]["status"]).to eq(png_status)
          expect(receipt["outputs"][1]["conformance"]).to include("status" => "unchecked")
        end
      end
    end
  end

  describe "receipt lifecycle" do
    it "invalidates a stale receipt before writing, so a failed run leaves none" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "broken.svg")
        File.write(input, %(<svg xmlns="http://www.w3.org/2000/svg"><g></svg>))
        out = File.join(dir, "out")
        FileUtils.mkdir_p(out)
        stale = File.join(out, "receipt.json")
        File.write(stale, '{"stale": true}')

        expect { described_class.call(input, out_dir: out, targets: [:print]) }
          .to raise_error(Claricle::ConversionError)
        expect(File.exist?(stale)).to be(false)
      end
    end

    it "replaces an existing receipt on a successful publish" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        out = File.join(dir, "out")
        FileUtils.mkdir_p(out)
        File.write(File.join(out, "receipt.json"), '{"stale": true}')

        receipt = described_class.call(input, out_dir: out, targets: [:html])

        expect(receipt_in(out)).to eq(receipt)
      end
    end
  end

  describe "overwrite guards" do
    it "refuses an output that would overwrite the input" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)

        expect { described_class.call(input, out_dir: dir, targets: [:html]) }
          .to raise_error(Claricle::InvocationError, /Output would overwrite input/)
        expect(File.binread(input)).to eq(File.binread(fixture("conform/valid.svg")))
      end
    end

    it "refuses a receipt that would overwrite the input" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "receipt.json")
        FileUtils.cp(fixture("conform/valid.svg"), input)

        expect { described_class.call(input, out_dir: dir) }
          .to raise_error(Claricle::InvocationError, /Receipt would overwrite input/)
        expect(File.binread(input)).to eq(File.binread(fixture("conform/valid.svg")))
      end
    end
  end

  describe "format and target errors" do
    it "refuses a detected format that Publish does not accept" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.png")
        FileUtils.cp(fixture("inspect/valid.png"), input)

        expect { described_class.call(input, out_dir: File.join(dir, "out")) }
          .to raise_error(Claricle::InvalidFormatError,
                          "Invalid format 'png'. Supported formats: emf, ps, eps, svg")
      end
    end

    it "raises UnknownFormat for bytes with no known signature" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "noise.bin")
        File.write(input, "not an image at all")

        expect { described_class.call(input, out_dir: File.join(dir, "out")) }
          .to raise_error(Claricle::UnknownFormat)
      end
    end

    it "refuses an unknown publish target" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)

        expect { described_class.call(input, out_dir: File.join(dir, "out"), targets: [:screen]) }
          .to raise_error(Claricle::InvocationError, "Unknown publish target: screen")
      end
    end

    it "raises ConformanceUnavailable when the svg validator cannot be loaded" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        allow(Kernel).to receive(:require).and_wrap_original do |original, feature, *rest|
          raise LoadError, "cannot load such file -- #{feature}" if feature == "eikogram/svg/conform"

          original.call(feature, *rest)
        end

        expect { described_class.call(input, out_dir: File.join(dir, "out"), targets: [:html]) }
          .to raise_error(Claricle::ConformanceUnavailable,
                          /Cannot load svg_conform for publishing/)
      end
    end

    it "raises ConformanceUnavailable when the png validator cannot be loaded" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.eps")
        FileUtils.cp(fixture("convert/rect_and_line.eps"), input)
        allow(Kernel).to receive(:require).and_wrap_original do |original, feature, *rest|
          if feature == "eikopixel/png/services/validation_orchestrator"
            raise LoadError, "cannot load such file -- #{feature}"
          end

          original.call(feature, *rest)
        end

        expect { described_class.call(input, out_dir: File.join(dir, "out"), targets: [:print]) }
          .to raise_error(Claricle::ConformanceUnavailable,
                          /Cannot load png_conform for publishing/)
      end
    end
  end

  describe "fonts" do
    let(:font_path) { File.expand_path("../fixtures/fonts/postsvg-test.ttf", __dir__) }

    def text_svg(family)
      <<~SVG.delete("\n")
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"
             viewBox="0 0 64 64"><text x="4" y="32" font-family="#{family}"
             font-size="16">A</text></svg>
      SVG
    end

    it "passes fonts through to Eikogram::Svg::Svg#to_png" do
      require "svgpng"
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        File.write(input, text_svg("Postsvg Test"))
        face = Svgpng::FontFace.new(bytes: File.binread(font_path), source_id: font_path,
                                    family: "Postsvg Test")

        receipt = described_class.call(input, out_dir: File.join(dir, "out"), targets: [:print],
                                              fonts: { "Postsvg Test" => [face] })

        expect(receipt["outputs"].last["conformance"]["status"]).to eq("pass")
      end
    end

    it "passes fallback fonts through to the renderer" do
      require "svgpng"
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        File.write(input, text_svg("Missing Family"))
        face = Svgpng::FontFace.new(bytes: File.binread(font_path), source_id: font_path,
                                    family: "Postsvg Test")

        receipt = described_class.call(input, out_dir: File.join(dir, "out"), targets: [:print],
                                              fallback_fonts: [face])

        expect(receipt["outputs"].last["conformance"]["status"]).to eq("pass")
      end
    end

    it "raises a ConversionError when a text face is missing" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        File.write(input, text_svg("Postsvg Test"))

        expect { described_class.call(input, out_dir: File.join(dir, "out"), targets: [:print]) }
          .to raise_error(Claricle::ConversionError, /No font face was given/)
      end
    end
  end

  describe "determinism" do
    it "produces identical bytes and verdicts across runs" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.eps")
        FileUtils.cp(fixture("convert/rect_and_line.eps"), input)
        first = described_class.call(input, out_dir: File.join(dir, "one"))
        second = described_class.call(input, out_dir: File.join(dir, "two"))

        normalize = ->(receipt) { receipt["outputs"].map { |o| o.except("path") } }
        expect(normalize.call(second)).to eq(normalize.call(first))
        expect(File.binread(first["outputs"][0]["path"]))
          .to eq(File.binread(second["outputs"][0]["path"]))
        expect(File.binread(first["outputs"][2]["path"]))
          .to eq(File.binread(second["outputs"][2]["path"]))
      end
    end
  end

  describe "the `claricle publish` command" do
    def run_cli(*argv)
      previous = $stdout
      $stdout = StringIO.new
      error = StringIO.new
      code = Claricle::Cli::Runner.run(argv, output: error)
      [code, $stdout.string, error.string]
    ensure
      $stdout = previous
    end

    it "prints compact JSON with --json and exits 0 for a conformant publish" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)
        out = File.join(dir, "out")

        code, stdout, stderr = run_cli("publish", input, "--targets", "html", "--out", out, "--json")

        expect(code).to eq(0)
        expect(stderr).to eq("")
        expect(stdout.lines.size).to eq(1)
        expect(JSON.parse(stdout)).to eq(receipt_in(out))
        expect(File.exist?(File.join(out, "receipt.json"))).to be(true)
      end
    end

    it "prints a pretty receipt without --json" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)

        code, stdout, = run_cli("publish", input, "--targets", "html",
                                "--out", File.join(dir, "out"))

        expect(code).to eq(0)
        expect(stdout.lines.size).to be > 1
        expect(stdout).to include("\n  \"input\": ")
      end
    end

    it "exits 4 when any output fails conformance, and still writes the receipt" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.emf")
        FileUtils.cp(fixture("convert/rect_and_line.emf"), input)
        out = File.join(dir, "out")

        code, stdout, = run_cli("publish", input, "--targets", "html", "--out", out)

        expect(code).to eq(4)
        expect(JSON.parse(stdout)).to eq(receipt_in(out))
        expect(receipt_in(out)["outputs"].first["conformance"]["status"]).to eq("fail")
      end
    end

    it "exits 2 for an unknown publish target" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)

        code, _, stderr = run_cli("publish", input, "--targets", "screen",
                                  "--out", File.join(dir, "out"))

        expect(code).to eq(2)
        expect(stderr).to include("Unknown publish target: screen")
      end
    end

    it "exits 2 when a required option is missing" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.svg")
        FileUtils.cp(fixture("conform/valid.svg"), input)

        code, _, stderr = run_cli("publish", input, "--out", File.join(dir, "out"))

        expect(code).to eq(2)
        expect(stderr).to include("--targets")
      end
    end

    it "exits 3 for a detected input format Publish does not accept" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "figure.png")
        FileUtils.cp(fixture("inspect/valid.png"), input)

        code, _, stderr = run_cli("publish", input, "--targets", "html",
                                  "--out", File.join(dir, "out"))

        expect(code).to eq(3)
        expect(stderr).to include("Invalid format 'png'")
      end
    end

    it "exits 2 for a missing input file" do
      Dir.mktmpdir do |dir|
        code, _, stderr = run_cli("publish", File.join(dir, "nope.svg"),
                                  "--targets", "html", "--out", File.join(dir, "out"))

        expect(code).to eq(2)
        expect(stderr).to include("No such file")
      end
    end

    it "is listed in help with its options" do
      expect(Claricle::Cli.all_commands.keys).to include("publish")

      code, stdout, = run_cli("help", "publish")
      expect(code).to eq(0)
      expect(stdout).to include("--targets")
      expect(stdout).to include("--out")
      expect(stdout).to include("--json")
    end
  end
end
