# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require "eikogram/cgm"
require_relative "../../support/cgm_builder"
require_relative "../../support/webcgm_fixture"

# CGM in the hub: clear-text detection, metadata inspection, the WebCGM 2.1
# conformance lens, and the conversion targets the hub already carries.
RSpec.describe "Claricle CGM operations" do
  registry = Claricle.const_get(:Registry)
  cgm_fixtures = File.expand_path("../../fixtures/cgm", __dir__)
  convert_fixtures = File.expand_path("../../fixtures/convert", __dir__)
  lines_binary = File.binread(File.join(cgm_fixtures, "lines.cgm"))
  text_binary = File.binread(File.join(cgm_fixtures, "text.cgm"))
  sample_binary = File.binread(File.join(convert_fixtures, "sample.cgm"))
  sample_clear = Eikogram::Cgm.parse(sample_binary).to_cleartext

  def inspect_content(bytes)
    Claricle::Image.from_content(bytes, format: :cgm).inspection
  end

  def conform_content(bytes)
    Claricle::Image.from_content(bytes, format: :cgm).conformance_report
  end

  describe "clear-text detection" do
    it "detects clear-text CGM from content and from a path" do
      expect(Claricle.detect(sample_clear)).to eq(:cgm)

      Dir.mktmpdir do |dir|
        path = File.join(dir, "drawing.cgm")
        File.binwrite(path, sample_clear)
        expect(Claricle::Image.from_path(path).format).to eq(:cgm)
      end
    end

    it "detects clear-text CGM read from an IO" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "drawing.cgm")
        File.binwrite(path, sample_clear)
        File.open(path, "rb") { |io| expect(Claricle.detect(io)).to eq(:cgm) }
      end
    end

    it "accepts leading comments, whitespace, lowercase and the null characters in a name" do
      content = "  % a comment %\n beg_mf 'x';\n endmf;\n"

      expect(Eikogram::Cgm.parse_cleartext(content).encoding).to eq(:clear_text)
      expect(Claricle.detect(content)).to eq(:cgm)
    end

    it "accepts the long element-name spellings" do
      content = "BEGMETAFILE 'x'; ENDMETAFILE;"

      expect(Claricle.detect(content)).to eq(:cgm)
    end

    it "does not take a longer element name for BEGMF" do
      expect { Claricle.detect("BEGMFTY 'x';") }.to raise_error(Claricle::UnknownFormat)
    end

    it "does not take an unterminated comment before the header for clear-text CGM" do
      expect { Claricle.detect("% no closing delimiter BEGMF 'x';") }
        .to raise_error(Claricle::UnknownFormat)
    end
  end

  describe "inspection" do
    it "reports binary metadata and dimensions from the first picture" do
      inspection = inspect_content(lines_binary)

      expect(inspection).to have_attributes(
        format: "cgm", width: 200.0, height: 100.0, dpi: nil,
        color_space: nil, parse_status: "ok", issues: []
      )
      expect(inspection.meta).to eq(
        "encoding" => "binary", "version" => 1, "vdc_type" => "integer",
        "element_count" => 14, "picture_count" => 1,
        "picture_names" => ["picture"],
        "vdc_extents" => [
          { "first_corner" => { "x" => 0, "y" => 0 },
            "second_corner" => { "x" => 200, "y" => 100 } }
        ],
        "font_list" => []
      )
    end

    it "reports clear-text metadata with the same dimensions as the binary source" do
      binary = inspect_content(sample_binary)
      clear = inspect_content(sample_clear)

      expect(clear).to have_attributes(
        format: "cgm", width: 100.0, height: 50.0, parse_status: "ok", issues: []
      )
      expect(clear.meta["encoding"]).to eq("clear_text")
      expect(binary.meta["encoding"]).to eq("binary")
      expect(clear.meta.except("encoding")).to eq(binary.meta.except("encoding"))
    end

    it "exposes the font list and character coding announcer" do
      expect(inspect_content(text_binary).meta["font_list"])
        .to eq(["Helvetica", "Courier Bold"])
      expect(inspect_content(WebCgmFixture.valid).meta["character_coding_announcer"])
        .to eq("basic_8_bit")
    end

    it "inspects a clear-text metafile read from a path" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "drawing.cgm")
        File.binwrite(path, sample_clear)
        inspection = Claricle::Image.from_path(path).inspection

        expect(inspection).to have_attributes(
          format: "cgm", width: 100.0, height: 50.0, parse_status: "ok"
        )
        expect(inspection.meta["encoding"]).to eq("clear_text")
      end
    end

    it "reports a truncated binary metafile as failed with its parse errors" do
      inspection = inspect_content(lines_binary[0, 20])

      expect(inspection).to have_attributes(
        format: "cgm", width: nil, height: nil, meta: nil, parse_status: "failed"
      )
      expect(inspection.issues.map { |issue| [issue.severity, issue.code, issue.location&.byte_offset] })
        .to eq([["error", "cgm.parse_error", 12], ["error", "cgm.parse_error", 20]])
    end

    it "reports malformed clear text as failed with the delegate's offset" do
      inspection = Claricle::Image.from_content("BEGMF 'unterminated;").inspection

      expect(inspection).to have_attributes(format: "cgm", parse_status: "failed", meta: nil)
      expect(inspection.issues.map { |issue| [issue.code, issue.location&.byte_offset] })
        .to eq([["cgm.parse_error", 6]])
      expect(inspection.issues.first.message).to include("unterminated string")
    end

    it "reports metadata without picture fields when a picture has no END PICTURE" do
      bytes = CgmBuilder.new.element(0, 1, CgmBuilder.string("x"))
                        .element(1, 1, CgmBuilder.int(1))
                        .element(0, 3, CgmBuilder.string("p"))
                        .element(0, 2).bytes
      inspection = inspect_content(bytes)

      expect(inspection).to have_attributes(
        parse_status: "ok", width: nil, height: nil, issues: []
      )
      expect(inspection.meta).to include("picture_count" => 0, "vdc_extents" => [])
    end

    it "scrubs binary font names so the report serializes as JSON" do
      bytes = CgmBuilder.new.element(0, 1, CgmBuilder.string("x"))
                        .element(1, 1, CgmBuilder.int(1))
                        .element(1, 13, CgmBuilder.string("Bad\xFF".b))
                        .element(0, 2).bytes
      inspection = inspect_content(bytes)

      expect(inspection.meta["font_list"].first).to be_valid_encoding
      expect(JSON.parse(inspection.to_json)["meta"]["font_list"])
        .to eq([inspection.meta["font_list"].first])
    end
  end

  describe "conformance_report" do
    it "accepts a conforming binary WebCGM 2.1 metafile" do
      report = conform_content(WebCgmFixture.valid)

      expect(report).to have_attributes(
        format: "cgm", profile: "webcgm-2.1",
        validator_version: Eikogram::Cgm::VERSION, issues: [], valid: :yes
      )
    end

    it "maps WebCGM diagnostics with their requirement ids and byte offsets" do
      report = conform_content(lines_binary)

      expect(report.valid).to eq(:no)
      expect(report.issues.map(&:code)).to all(start_with("webcgm."))
      expect(report.issues.map(&:severity).uniq).to eq(["error"])
      unknown = report.issues.find { |issue| issue.code == "webcgm.unknown_element" }
      expect(unknown.location.byte_offset).to eq(34)
      expect(unknown.message).to include("not in the ISO/IEC 8632-1 inventory")
    end

    it "reports a minimal malformed binary metafile with the required descriptors" do
      report = conform_content(WebCgmFixture.invalid)

      expect(report.valid).to eq(:no)
      expect(report.issues.map(&:code))
        .to include("webcgm.missing_metafile_description", "webcgm.missing_metafile_element_list")
    end

    it "reports clear-text CGM through the same WebCGM 2.1 lens" do
      report = conform_content(sample_clear)

      expect(report).to have_attributes(format: "cgm", profile: "webcgm-2.1", valid: :no)
      expect(report.issues.map(&:code)).to include("webcgm.non_binary_encoding")
    end

    it "reports malformed clear text as nonconformance rather than raising" do
      report = Claricle::Image.from_content("BEGMF 'unterminated;").conformance_report

      expect(report).to have_attributes(format: "cgm", profile: "webcgm-2.1", valid: :no)
      expect(report.issues.map { |issue| [issue.severity, issue.code, issue.location&.byte_offset] })
        .to eq([["error", "cgm.parse_error", 6]])
    end

    it "conforms CGM files through the path API and accepts its own profile name" do
      Dir.mktmpdir do |dir|
        valid_path = File.join(dir, "valid.cgm")
        invalid_path = File.join(dir, "invalid.cgm")
        File.binwrite(valid_path, WebCgmFixture.valid)
        File.binwrite(invalid_path, WebCgmFixture.invalid)

        expect(Claricle.conform?(valid_path)).to be(true)
        expect(Claricle.conform?(invalid_path)).to be(false)
        report = Claricle.conformance_report(valid_path)
        expect(report).to have_attributes(
          source_path: valid_path, format: "cgm", profile: "webcgm-2.1", valid: :yes
        )
        expect(Claricle.conformance_report(valid_path, profile: report.profile).profile)
          .to eq(report.profile)
        expect { Claricle.conformance_report(valid_path, profile: "base") }
          .to raise_error(Claricle::UnsupportedProfile, /:cgm does not define profile "base"/)
      end
    end

    it "exits 0 for a conforming and 1 for a nonconforming CGM through the CLI" do
      Dir.mktmpdir do |dir|
        File.binwrite(File.join(dir, "valid.cgm"), WebCgmFixture.valid)
        File.binwrite(File.join(dir, "invalid.cgm"), WebCgmFixture.invalid)

        Dir.chdir(dir) do
          expect { expect(Claricle::Cli::Runner.run(%w[conform valid.cgm], output: StringIO.new)).to eq(0) }
            .to output("valid.cgm: yes\n").to_stdout
          expect { expect(Claricle::Cli::Runner.run(%w[conform invalid.cgm], output: StringIO.new)).to eq(1) }
            .to output(/invalid\.cgm: no\n {2}error \[webcgm\.missing_metafile_description\]/).to_stdout
        end
      end
    end
  end

  describe "formats output" do
    it "advertises inspect, conform and the WebCGM 2.1 profile for CGM" do
      expect(registry.capabilities_for(:cgm)).to eq(%i[inspect conform convert])
      expect(registry.profiles_for(:cgm)).to eq([:"webcgm-2.1"])
    end

    it "advertises the PDF target without the hub and the hub's targets with it" do
      targets = registry.convert_targets_for(:cgm)
      expect(targets).to include(:pdf)
      if Claricle::Native.available?
        expect(targets).to include(:svg, :emf, :ps, :eps)
      else
        expect(targets).to eq([:pdf])
      end
    end

    it "prints CGM with its operations in the formats table and JSON" do
      stdout = StringIO.new
      previous = $stdout
      $stdout = stdout
      begin
        expect(Claricle::Cli::Runner.run(["formats", "--json"], output: StringIO.new)).to eq(0)
      ensure
        $stdout = previous
      end
      row = JSON.parse(stdout.string).find { |entry| entry["format"] == "cgm" }

      expect(row).to include("inspect" => true, "conform" => true, "convert" => true)
      expect(row["convert_to"]).to eq(registry.convert_targets_for(:cgm).map(&:to_s))
    end
  end

  describe "conversion" do
    it "converts binary and clear-text CGM to PDF" do
      [sample_binary, sample_clear].each do |content|
        conversion = Claricle::Image.from_content(content, format: :cgm).convert(to: :pdf)

        expect(conversion).to have_attributes(source_format: "cgm", target_format: "pdf")
        expect(Claricle.detect(conversion.content)).to eq(:pdf)
        expect(Claricle::Image.from_content(conversion.content, format: :pdf).inspection.parse_status)
          .to eq("ok")
      end
    end

    it "converts CGM to every vector target the hub carries" do
      skip "claricle-ffi hub library not loadable" unless Claricle::Native.available?

      [sample_binary, sample_clear].each do |content|
        %i[svg emf ps eps pdf].each do |target|
          conversion = Claricle::Image.from_content(content, format: :cgm).convert(to: target)

          expect(conversion).to have_attributes(
            source_format: "cgm", target_format: target.to_s
          )
          expect(conversion.content).not_to be_empty
          expect(Claricle.detect(conversion.content)).to eq(target)
        end
      end
    end

    it "converts clear-text CGM to PDF through the Ruby handler" do
      image = Claricle::Image.from_content(sample_clear, format: :cgm)
      handler = Claricle.const_get(:Handlers).const_get(:Cgm).new
      conversion = handler.convert(image, to: :pdf)

      expect(conversion.target_format).to eq("pdf")
      expect(Claricle.detect(conversion.content)).to eq(:pdf)
    end
  end
end
