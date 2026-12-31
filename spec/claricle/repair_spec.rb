# frozen_string_literal: true

require "digest"
require "json"
require "stringio"
require "tmpdir"

require_relative "../support/pdf_builder"

RSpec.describe "Claricle repair" do
  ns = "http://www.w3.org/2000/svg"

  valid_svg = %(<svg xmlns="#{ns}" width="10" height="10" viewBox="0 0 10 10"><rect width="10" height="10"/></svg>)
  no_viewbox = %(<svg xmlns="#{ns}" width="64" height="64"><rect width="64" height="64"/></svg>)
  malformed = %(<svg xmlns="#{ns}"><rect></svg>)

  def with_file(content, name: "in.svg")
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, content)
      yield dir, path
    end
  end

  def run_cli(*argv)
    stdout = StringIO.new
    stderr = StringIO.new
    previous = [$stdout, $stderr]
    $stdout = stdout
    $stderr = stderr
    code = Claricle::Cli::Runner.run(argv, output: stderr)
    [code, stdout.string, stderr.string]
  ensure
    $stdout, $stderr = previous
  end

  describe "the Ruby API" do
    it "treats a conformant SVG as a no-op and copies its bytes unchanged" do
      with_file(valid_svg) do |dir, source|
        output = File.join(dir, "copy.svg")

        result = Claricle.repair(source, output: output)

        expect(result.valid).to eq("yes")
        expect(result.changed).to be(false)
        expect(result.fixes).to eq([])
        expect(result.issues).to eq([])
        expect(result.output).to eq(valid_svg.b)
        expect(result.output_bytes).to eq(valid_svg.bytesize)
        expect(result.output_sha256).to eq(Digest::SHA256.hexdigest(valid_svg))
        expect(result.output_path).to eq(output)
        expect(File.binread(output)).to eq(valid_svg.b)
        expect(File.binread(source)).to eq(valid_svg.b)
      end
    end

    it "writes nothing without output: and exposes the candidate bytes on the result" do
      with_file(valid_svg) do |dir, source|
        result = Claricle.repair(source)

        expect(result.output_path).to be_nil
        expect(result.output).to eq(valid_svg.b)
        expect(Dir.children(dir)).to eq(["in.svg"])
      end
    end

    it "adds a missing viewBox deterministically and re-validates clean" do
      with_file(no_viewbox) do |dir, source|
        output = File.join(dir, "fixed.svg")

        result = Claricle.repair(source, output: output)

        expect(result.valid).to eq("yes")
        expect(result.changed).to be(true)
        expect(result.fixes.map(&:code)).to eq(["viewbox_generation"])
        expect(result.fixes.first.message).to include("viewBox")
        expect(result.fixes.first.details["remediation"]).to eq("ViewboxRemediation")
        expect(result.fixes.first.details["changes"].first["type"]).to eq("attribute_added")
        expect(result.issues).to eq([])
        expect(result.output).to include('viewBox="0 0 64 64"')
        expect(File.binread(output)).to eq(result.output)
        expect(Claricle.conform?(output)).to be(true)
        expect(File.binread(source)).to eq(no_viewbox.b)
      end
    end

    it "produces identical output and fix details on two runs" do
      with_file(no_viewbox) do |_dir, source|
        first = Claricle.repair(source)
        second = Claricle.repair(source)

        expect(first.output).to eq(second.output)
        expect(first.to_json).to eq(second.to_json)
        expect(first.fixes.first.details.to_s).not_to include("timestamp")
      end
    end

    it "accepts an SVG the detector rejected for a missing namespace declaration" do
      source_text = %(<svg width="64" height="64"><rect width="64" height="64"/></svg>)
      expect { Claricle.detect(source_text.b) }.to raise_error(Claricle::UnknownFormat)

      with_file(source_text) do |dir, source|
        output = File.join(dir, "fixed.svg")

        result = Claricle.repair(source, output: output)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code))
          .to eq(%w[svg.namespace_declaration_added viewbox_generation])
        expect(result.output).to include(%(xmlns="#{ns}"))
        expect(Claricle.conform?(output)).to be(true)
      end
    end

    it "repairs a prefixed SVG root with no namespace declaration" do
      source_text = <<~SVG.chomp
        <svg:svg width="10" height="10" viewBox="0 0 10 10"><svg:rect width="10" height="10"/></svg:svg>
      SVG

      with_file(source_text) do |_dir, source|
        result = Claricle.repair(source)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code)).to eq(["svg.namespace_declaration_added"])
        expect(result.output).to include(%(xmlns:svg="#{ns}"))
      end
    end

    it "removes illegal XML characters and leading whitespace before an XML declaration" do
      source_text = <<~SVG
         <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="#{ns}" width="10" height="20"><text>a\u0001b</text></svg>
      SVG

      with_file(source_text) do |_dir, source|
        result = Claricle.repair(source)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code))
          .to eq(%w[svg.illegal_character_removed svg.xml_declaration_position viewbox_generation])
        expect(result.output).not_to include("\u0001")
        expect(result.output).to start_with("<?xml")
        expect(result.output.dup.force_encoding(Encoding::UTF_8)).to include("<text>ab</text>")
      end
    end

    it "applies profile-specific namespace cleanup under lucid_fix" do
      source_text = <<~SVG.chomp
        <svg xmlns="#{ns}" xmlns:lucid="lucid" width="10" height="20" lucid:foo="1"><rect width="10" height="20"/></svg>
      SVG

      with_file(source_text) do |_dir, source|
        result = Claricle.repair(source, profile: :lucid_fix)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code)).to eq(%w[lucid_namespace_fix add_viewbox])
        expect(result.output).not_to include("lucid")
        expect(result.output).to include('viewBox="0 0 10 20"')
      end
    end

    it "applies the svg_1_2_rfc inkscape namespace remediation" do
      source_text = <<~SVG.chomp
        <svg xmlns="#{ns}" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" width="10" height="20" viewBox="0 0 10 20" inkscape:version="1.0"><rect width="10" height="20"/></svg>
      SVG

      with_file(source_text) do |_dir, source|
        result = Claricle.repair(source, profile: :svg_1_2_rfc)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code)).to eq(["inkscape_namespace_removal"])
        expect(result.output).not_to include("inkscape")
      end
    end

    it "repairs the canonical DrawBerry fixture with the safe svg_1_2_rfc remediations" do
      fixture = File.expand_path("../fixtures/canonical/svg/svgcheck-DrawBerry-sample-2.svg", __dir__)
      with_file(File.binread(fixture)) do |_dir, source|
        result = Claricle.repair(source, profile: :svg_1_2_rfc)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code)).to eq(%w[style_promotion inkscape_namespace_removal])
        expect(result.issues).to eq([])
        expect(result.output).not_to include("inkscape:", "xmlns:inkscape")
      end
    end

    it "removes external CSS references under no_external_css" do
      source_text = <<~SVG.chomp
        <svg xmlns="#{ns}" width="10" height="10" viewBox="0 0 10 10"><style>@import url("https://example.com/a.css");</style><rect width="10" height="10"/></svg>
      SVG

      with_file(source_text) do |_dir, source|
        result = Claricle.repair(source, profile: :no_external_css)

        expect(result.valid).to eq("yes")
        expect(result.fixes.map(&:code)).to eq(["remove_external_css"])
        expect(result.output).not_to include("https://example.com/a.css")
      end
    end

    it "reports an unreparable malformed SVG without writing or claiming success" do
      with_file(malformed) do |dir, source|
        output = File.join(dir, "fixed.svg")

        result = Claricle.repair(source, output: output)

        expect(result.valid).to eq("no")
        expect(result.changed).to be(false)
        expect(result.fixes).to eq([])
        expect(result.issues.map(&:code)).to eq(["svg.not_well_formed"])
        expect(result.output).to eq(malformed.b)
        expect(result.output_path).to be_nil
        expect(File.exist?(output)).to be(false)
        expect(File.binread(source)).to eq(malformed.b)
      end
    end

    it "keeps the source and writes nothing when fixes leave a remaining error" do
      source_text = %(<svg xmlns="#{ns}"><text>a\u0001b</text></svg>)

      with_file(source_text) do |dir, source|
        output = File.join(dir, "fixed.svg")

        result = Claricle.repair(source, output: output)

        expect(result.valid).to eq("no")
        expect(result.changed).to be(true)
        expect(result.fixes.map(&:code)).to eq(["svg.illegal_character_removed"])
        expect(result.issues.map(&:code)).to include("viewbox_required")
        expect(result.output_path).to be_nil
        expect(File.exist?(output)).to be(false)
        expect(File.binread(source)).to eq(source_text.b)
      end
    end

    it "does not remove invalid ID references (no silent content loss)" do
      source_text = <<~SVG.chomp
        <svg xmlns="#{ns}" xmlns:lucid="lucid" width="10" height="20" lucid:foo="1"><use href="#missing"/></svg>
      SVG

      with_file(source_text) do |_dir, source|
        result = Claricle.repair(source, profile: :lucid_fix)

        expect(result.valid).to eq("no")
        expect(result.fixes.map(&:code)).to include("lucid_namespace_fix")
        expect(result.issues.map(&:code)).to eq(["invalid_id_references"])
        expect(result.output).to include("<use href=\"#missing\">")
      end
    end

    it "raises UnsupportedFormat for PDF and writes nothing" do
      Dir.mktmpdir do |dir|
        source = File.join(dir, "in.pdf")
        output = File.join(dir, "out.pdf")
        File.binwrite(source, PdfBuilder.document)

        expect { Claricle.repair(source, output: output) }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :pdf is not supported for repair")
        expect(File.exist?(output)).to be(false)
        expect(File.binread(source)).to eq(PdfBuilder.document)
      end
    end

    it "refuses a profile belonging to another format" do
      with_file(valid_svg) do |_dir, source|
        expect { Claricle.repair(source, profile: :pdf_a) }
          .to raise_error(Claricle::UnsupportedProfile)
      end
    end

    it "exposes a remediation hint on conform issues that have a safe repair" do
      with_file(no_viewbox) do |_dir, source|
        report = Claricle.conformance_report(source)

        expect(report.issues.map(&:code).uniq).to eq(["viewbox_required"])
        expect(report.issues.map(&:remediation).uniq).to eq(["viewbox_generation"])
        json = JSON.parse(report.to_json)
        expect(json["issues"].map { |issue| issue["remediation"] }.uniq)
          .to eq(["viewbox_generation"])
      end
    end

    it "keeps the optional remediation field absent for issues without a repair" do
      old = Claricle::Models::Issue.from_json(%({"severity":"error","code":"c","message":"m"}))
      expect(old.remediation).to be_nil
      expect(JSON.parse(old.to_json)).not_to have_key("remediation")

      with_hint = Claricle::Models::Issue.new(severity: "error", code: "c", message: "m",
                                              remediation: "viewbox_generation")
      expect(Claricle::Models::Issue.from_json(with_hint.to_json).remediation)
        .to eq("viewbox_generation")
    end

    it "serializes a structured result that round-trips without the bytes" do
      with_file(no_viewbox) do |_dir, source|
        result = Claricle.repair(source)
        json = JSON.parse(result.to_json)

        expect(json.keys).to eq(%w[source_path format profile validator_version fixes
                                   issues valid changed output_sha256 output_bytes])
        expect(json["fixes"].first.keys).to eq(%w[code message details])
        expect(json["profile"]).to eq("base")
        expect(json["validator_version"]).to eq(Eikogram::Svg::VERSION)
        expect(result.to_json).not_to include('"output"')

        reloaded = Claricle::Models::RepairResult.from_json(result.to_json)
        expect(reloaded.valid).to eq("yes")
        expect(reloaded.changed).to be(true)
        expect(reloaded.fixes.map(&:code)).to eq(["viewbox_generation"])
        expect(reloaded.output).to be_nil
      end
    end
  end

  describe "the CLI" do
    it "repairs a file, prints the fix, and exits 0" do
      with_file(no_viewbox) do |dir, source|
        output = File.join(dir, "fixed.svg")

        code, stdout, stderr = run_cli("repair", source, "--output", output)

        expect(code).to eq(0)
        expect(stdout).to include(": repaired (1 fix, 0 issues)")
        expect(stdout).to include("fixed [viewbox_generation]")
        expect(stderr).to eq("")
        expect(Claricle.conform?(output)).to be(true)
      end
    end

    it "emits the documented JSON shape and exits 0" do
      with_file(no_viewbox) do |dir, source|
        output = File.join(dir, "fixed.svg")

        code, stdout, stderr = run_cli("repair", source, "--output", output, "--json")

        expect(code).to eq(0)
        expect(stderr).to eq("")
        payload = JSON.parse(stdout)
        expect(payload).to include(
          "format" => "svg", "profile" => "base", "valid" => "yes",
          "changed" => true, "output_path" => output
        )
        expect(payload["fixes"].map { |fix| fix["code"] }).to eq(["viewbox_generation"])
        expect(payload["issues"]).to eq([])
        expect(payload).not_to have_key("output")
        expect(payload["output_bytes"]).to eq(File.size(output))
        expect(payload["output_sha256"]).to eq(Digest::SHA256.file(output).hexdigest)
      end
    end

    it "reports an already conformant file as unchanged and still writes it" do
      with_file(valid_svg) do |dir, source|
        output = File.join(dir, "copy.svg")

        code, stdout, = run_cli("repair", source, "--output", output)

        expect(code).to eq(0)
        expect(stdout).to include(": already conformant (0 fixes, 0 issues)")
        expect(File.binread(output)).to eq(valid_svg.b)
      end
    end

    it "exits 1 and leaves the destination absent when errors remain" do
      with_file(malformed) do |dir, source|
        output = File.join(dir, "fixed.svg")

        code, stdout, = run_cli("repair", source, "--output", output, "--json")

        expect(code).to eq(1)
        payload = JSON.parse(stdout)
        expect(payload["valid"]).to eq("no")
        expect(payload["issues"].map { |issue| issue["code"] }).to eq(["svg.not_well_formed"])
        expect(payload).not_to have_key("output_path")
        expect(File.exist?(output)).to be(false)
      end
    end

    it "exits 2 without --output and names the requirement" do
      with_file(valid_svg) do |_dir, source|
        code, _stdout, stderr = run_cli("repair", source)

        expect(code).to eq(2)
        expect(stderr).to include("repair needs --output FILE")
      end
    end

    it "refuses an existing destination without --force and accepts it with --force" do
      with_file(no_viewbox) do |dir, source|
        output = File.join(dir, "fixed.svg")
        File.write(output, "keep me")

        code, _stdout, stderr = run_cli("repair", source, "--output", output)
        expect(code).to eq(2)
        expect(stderr).to include("use --force to replace it")
        expect(File.read(output)).to eq("keep me")

        code, = run_cli("repair", source, "--output", output, "--force")
        expect(code).to eq(0)
        expect(File.read(output)).to include('viewBox="0 0 64 64"')
      end
    end

    it "exits 3 for a format with no deterministic repair" do
      Dir.mktmpdir do |dir|
        source = File.join(dir, "in.pdf")
        output = File.join(dir, "out.pdf")
        File.binwrite(source, PdfBuilder.document)

        code, _stdout, stderr = run_cli("repair", source, "--output", output)

        expect(code).to eq(3)
        expect(stderr).to include("format :pdf is not supported for repair")
        expect(File.exist?(output)).to be(false)
      end
    end

    it "exits 2 for an unknown or wrong-format profile" do
      with_file(valid_svg) do |dir, source|
        output = File.join(dir, "out.svg")

        expect(run_cli("repair", source, "--output", output, "--profile", "nope").first).to eq(2)
        expect(run_cli("repair", source, "--output", output, "--profile", "pdf_a").first).to eq(2)
      end
    end

    it "writes only repaired bytes to --output - and refuses --json with it" do
      with_file(no_viewbox) do |_dir, source|
        code, stdout, stderr = run_cli("repair", source, "--output", "-")

        expect(code).to eq(0)
        expect(stdout).to include('viewBox="0 0 64 64"')
        expect(stderr).to include(": repaired")

        code, = run_cli("repair", source, "--output", "-", "--json")
        expect(code).to eq(2)
      end
    end

    it "exposes only the dashed command spelling and lists it in help" do
      with_file(valid_svg) do |dir, source|
        output = File.join(dir, "out.svg")

        expect(run_cli("repair_file", source, "--output", output).first).to eq(2)
        expect(Claricle::Cli.all_commands.keys).to include("repair")
        code, stdout, = run_cli("help")
        expect(code).to eq(0)
        expect(stdout).to include("repair INPUT")
      end
    end
  end
end
