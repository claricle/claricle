# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "eikogram/svg"

RSpec.describe "PNG render options" do
  root = File.expand_path("../..", __dir__)
  valid_svg = File.join(root, "spec", "fixtures", "conform", "valid.svg")
  eps_fixture = File.join(root, "spec", "fixtures", "convert", "rect_and_line.eps")
  font_path = File.join(root, "spec", "fixtures", "fonts", "postsvg-test.ttf")
  png_options_class = Claricle.const_get(:PngOptions)

  def text_svg(family)
    <<~SVG.delete("\n")
      <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"
           viewBox="0 0 64 64"><text x="4" y="32" font-family="#{family}"
           font-size="16">A</text></svg>
    SVG
  end

  def png_dimensions(path)
    png = Eikogram::Svg::Png.new(File.binread(path))
    [png.width.to_i, png.height.to_i]
  end

  describe Claricle.const_get(:PngOptions) do
    it "returns nil when no option was given" do
      expect(png_options_class.build(nil, target: :png)).to be_nil
      expect(png_options_class.build({}, target: :eps)).to be_nil
      expect(png_options_class.build({ width: nil, font: [] }, target: :eps)).to be_nil
    end

    it "builds the renderer keywords from strings, symbols and integers" do
      keywords = png_options_class.build(
        { "width" => "40", height: 20, scale: "2", background: "#ffffff" }, target: :png
      )

      expect(keywords).to eq(
        profile: { width: 40, height: 20, scale: "2", background: "#ffffff" },
        fonts: {}, fallback_fonts: []
      )
    end

    it "refuses PNG-only options for a non-PNG target" do
      expect { png_options_class.build({ width: "40" }, target: :eps) }
        .to raise_error(Claricle::ConversionError,
                        "Font and render-profile options require PNG output")
    end

    it "refuses an invalid pixel dimension" do
      expect { png_options_class.build({ width: "wide" }, target: :png) }
        .to raise_error(Claricle::ConversionError, "Invalid PNG width: wide")
    end

    it "groups repeated font assignments by family" do
      assignment = "Postsvg Test=#{font_path}"
      keywords = png_options_class.build({ font: [assignment, assignment] }, target: :png)

      expect(keywords[:fonts].keys).to eq(["Postsvg Test"])
      expect(keywords[:fonts]["Postsvg Test"].size).to eq(2)
      expect(keywords[:fonts]["Postsvg Test"]).to all(be_a(Svgpng::FontFace))
    end

    it "lists fallback faces in order" do
      assignment = "Postsvg Test=#{font_path}"
      keywords = png_options_class.build({ fallback_font: [assignment] }, target: :png)

      expect(keywords[:fallback_fonts].size).to eq(1)
      expect(keywords[:fallback_fonts].first.family).to eq("Postsvg Test")
    end

    it "refuses a font assignment without FAMILY=PATH" do
      expect { png_options_class.build({ font: ["missing-equals"] }, target: :png) }
        .to raise_error(Claricle::ConversionError, "Font option must be FAMILY=PATH")
    end

    it "refuses a font file that cannot be read" do
      expect { png_options_class.build({ font: ["Postsvg Test=/no/such/font.ttf"] }, target: :png) }
        .to raise_error(Claricle::ConversionError, /Cannot read font/)
    end

    it "loads fonts from a manifest and refuses combining it with explicit fonts" do
      Dir.mktmpdir do |dir|
        manifest = File.join(dir, "fonts.yml")
        File.write(manifest, "fonts:\n  Postsvg Test:\n    - #{font_path}\nfallback_fonts: []\n")

        keywords = png_options_class.build({ font_manifest: manifest }, target: :png)
        expect(keywords[:fonts].keys).to eq(["Postsvg Test"])
        expect(keywords[:fallback_fonts]).to eq([])

        expect do
          png_options_class.build({ font_manifest: manifest, font: ["Postsvg Test=#{font_path}"] },
                                  target: :png)
        end.to raise_error(Claricle::ConversionError,
                           "--font-manifest cannot be combined with --font or --fallback-font")
      end
    end

    it "refuses a missing manifest" do
      expect { png_options_class.build({ font_manifest: "/no/such/fonts.yml" }, target: :png) }
        .to raise_error(Claricle::ConversionError, /Font manifest not found/)
    end
  end

  describe "Claricle.convert with png_options" do
    it "leaves the default PNG path unchanged when no options are given" do
      Dir.mktmpdir do |dir|
        default = Claricle.convert(valid_svg, to: :png, output: File.join(dir, "default.png"))
        empty = Claricle.convert(valid_svg, to: :png, output: File.join(dir, "empty.png"),
                                            png_options: {})

        expect(empty.content).to eq(default.content)
        expect(empty.lossiness).to eq(default.lossiness)
      end
    end

    it "renders the requested pixel size and background" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "sized.png")
        conversion = Claricle.convert(valid_svg, to: :png, output: output,
                                                 png_options: { width: "40", height: "20",
                                                                background: "#ffffff" })

        expect(png_dimensions(output)).to eq([40, 20])
        expect(conversion.target_format).to eq("png")
        expect(conversion.lossiness).to eq("lossless")
        expect(conversion.loss).to eq([])
        expect(conversion.output_path).to eq(output)
      end
    end

    it "scales the rendered PNG" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "scaled.png")
        Claricle.convert(valid_svg, to: :png, output: output, png_options: { scale: "2" })

        expect(png_dimensions(output)).to eq([128, 128])
      end
    end

    it "renders a converted vector source and composes its lossiness" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "figure.png")
        conversion = Claricle.convert(eps_fixture, to: :png, output: output,
                                                   png_options: { width: "40" })

        expect(conversion.source_format).to eq("eps")
        expect(conversion.target_format).to eq("png")
        expect(conversion.lossiness).to eq("unknown")
        expect(conversion.loss).to be_nil
        expect(png_dimensions(output).first).to eq(40)
      end
    end

    it "refuses PNG options with a non-PNG target before writing anything" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.eps")

        expect do
          Claricle.convert(valid_svg, to: :eps, output: output, png_options: { width: "40" })
        end.to raise_error(Claricle::ConversionError,
                           "Font and render-profile options require PNG output")
        expect(File.exist?(output)).to be(false)
      end
    end

    it "renders text with an explicit font" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "text.svg")
        File.write(input, text_svg("Postsvg Test"))
        output = File.join(dir, "text.png")

        conversion = Claricle.convert(input, to: :png, output: output,
                                             png_options: { font: ["Postsvg Test=#{font_path}"] })

        expect(conversion.lossiness).to eq("lossless")
        expect(png_dimensions(output)).to eq([64, 64])
      end
    end

    it "reports a missing font face as a ConversionError" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "text.svg")
        File.write(input, text_svg("Postsvg Test"))

        expect do
          Claricle.convert(input, to: :png, output: File.join(dir, "text.png"),
                                  png_options: { background: "#ffffff" })
        end.to raise_error(Claricle::ConversionError, /No font face was given for font family/)
      end
    end

    it "records font substitutions as lossy loss entries" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "text.svg")
        File.write(input, text_svg("Missing Font"))
        output = File.join(dir, "text.png")

        conversion = Claricle.convert(input, to: :png, output: output,
                                             png_options: {
                                               fallback_font: ["Postsvg Test=#{font_path}"]
                                             })

        expect(conversion.lossiness).to eq("lossy")
        expect(conversion.loss).to contain_exactly(
          hash_including("code" => "font_substitution",
                         "detail" => a_string_including("Missing Font", "U+0041"))
        )
        expect(File.exist?(output)).to be(true)
      end
    end

    it "renders through Eikogram's PNG renderer even without the native hub lane" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "sized.png")
        conversion = Claricle.convert(valid_svg, to: :png, output: output,
                                                 png_options: { width: "24", height: "24" })

        expect(conversion.source_format).to eq("svg")
        expect(png_dimensions(output)).to eq([24, 24])
      end
    end
  end

  describe "the `claricle convert` PNG options" do
    def run_cli(*argv)
      previous_stdout = $stdout
      previous_stderr = $stderr
      $stdout = StringIO.new
      $stderr = StringIO.new
      error = StringIO.new
      code = Claricle::Cli::Runner.run(argv, output: error)
      [code, $stdout.string, error.string + $stderr.string]
    ensure
      $stdout = previous_stdout
      $stderr = previous_stderr
    end

    it "forwards --width, --height and --background" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.png")
        code, stdout, stderr = run_cli("convert", valid_svg, "--to", "png", "--output", output,
                                       "--width", "40", "--height", "20", "--background", "#ffffff")

        expect([code, stderr]).to eq([0, ""])
        expect(stdout).to eq("#{valid_svg} -> png: #{output} (lossless)\n")
        expect(png_dimensions(output)).to eq([40, 20])
      end
    end

    it "forwards --scale" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.png")
        code, = run_cli("convert", valid_svg, "--to", "png", "--output", output, "--scale", "2")

        expect(code).to eq(0)
        expect(png_dimensions(output)).to eq([128, 128])
      end
    end

    it "forwards --font, --fallback-font and --font-manifest" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "text.svg")
        File.write(input, text_svg("Postsvg Test"))
        manifest = File.join(dir, "fonts.yml")
        File.write(manifest, "fonts:\n  Postsvg Test:\n    - #{font_path}\n")

        code, = run_cli("convert", input, "--to", "png", "--output", File.join(dir, "a.png"),
                        "--font", "Postsvg Test=#{font_path}")
        expect(code).to eq(0)

        code, = run_cli("convert", input, "--to", "png", "--output", File.join(dir, "b.png"),
                        "--font-manifest", manifest)
        expect(code).to eq(0)

        fallback_input = File.join(dir, "fallback.svg")
        File.write(fallback_input, text_svg("Missing Font"))
        code, stdout, stderr = run_cli("convert", fallback_input, "--to", "png",
                                       "--output", File.join(dir, "c.png"),
                                       "--fallback-font", "Postsvg Test=#{font_path}")
        expect(code).to eq(0)
        expect(stdout).to include("(lossy)")
        expect(stderr).to include("is lossy")
      end
    end

    it "refuses PNG options with a non-PNG target, exiting 4" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.eps")
        code, _, stderr = run_cli("convert", valid_svg, "--to", "eps", "--output", output,
                                  "--width", "40")

        expect(code).to eq(4)
        expect(stderr).to include("Font and render-profile options require PNG output")
        expect(File.exist?(output)).to be(false)
      end
    end

    it "exits 4 for an invalid pixel dimension" do
      Dir.mktmpdir do |dir|
        code, _, stderr = run_cli("convert", valid_svg, "--to", "png",
                                  "--output", File.join(dir, "out.png"), "--width", "wide")

        expect(code).to eq(4)
        expect(stderr).to include("Invalid PNG width: wide")
      end
    end

    it "exits 4 when --font-manifest is combined with --font" do
      Dir.mktmpdir do |dir|
        manifest = File.join(dir, "fonts.yml")
        File.write(manifest, "fonts:\n  Postsvg Test:\n    - #{font_path}\n")
        code, _, stderr = run_cli("convert", valid_svg, "--to", "png",
                                  "--output", File.join(dir, "out.png"),
                                  "--font-manifest", manifest,
                                  "--font", "Postsvg Test=#{font_path}")

        expect(code).to eq(4)
        expect(stderr).to include("--font-manifest cannot be combined")
      end
    end

    it "keeps the PNG conversion path unchanged when no option is given" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.png")
        code, stdout, = run_cli("convert", valid_svg, "--to", "png", "--output", output)

        expect(code).to eq(0)
        expect(stdout).to include("(lossless)")
        expect(png_dimensions(output)).to eq([64, 64])
      end
    end

    it "accepts -f and -o as aliases for --to and --output" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "out.png")
        code, = run_cli("convert", valid_svg, "-f", "png", "-o", output, "--width", "32",
                        "--height", "32")

        expect(code).to eq(0)
        expect(png_dimensions(output)).to eq([32, 32])

        help_code, help, = run_cli("help", "convert")
        expect(help_code).to eq(0)
        expect(help).to include("-f, [--to=TO]")
        expect(help).to include("-o, [--output=OUTPUT]")
      end
    end

    it "emits the loss entries in the JSON result" do
      Dir.mktmpdir do |dir|
        input = File.join(dir, "text.svg")
        File.write(input, text_svg("Missing Font"))
        output = File.join(dir, "out.png")
        code, stdout, = run_cli("convert", input, "--to", "png", "--output", output,
                                "--fallback-font", "Postsvg Test=#{font_path}", "--json")

        expect(code).to eq(0)
        result = JSON.parse(stdout).first["result"]
        expect(result["lossiness"]).to eq("lossy")
        expect(result["loss"]).to include(
          hash_including("code" => "font_substitution")
        )
      end
    end
  end
end
