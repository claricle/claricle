# frozen_string_literal: true

require "eikogram-ps"
require "stringio"
require "tmpdir"

RSpec.describe "Claricle PostScript conformance" do
  def fixture(name)
    File.expand_path("../../fixtures/inspect/#{name}", __dir__)
  end

  def detector_fixture(name)
    File.expand_path("../../fixtures/detector/#{name}", __dir__)
  end

  def ps_source(body, header: "%!PS-Adobe-3.0")
    "#{header}\n#{body}\n"
  end

  def report_for(source, format: :ps, **options)
    Claricle::Image.from_content(source, format: format).conformance_report(**options)
  end

  # The DOS/Windows binary-preview EPS shape: signature, declared
  # [offset, length] fields, a binary preview, the PostScript program and
  # trailing bytes the wrapper never declares.
  def binary_eps(postscript, preview: "(unterminated".b, trailing: "{bad trailing".b)
    offset = 30 + preview.bytesize
    "\xC5\xD0\xD3\xC6".b +
      [offset, postscript.bytesize, 30, preview.bytesize, 0, 0].pack("V6") +
      [0xFFFF].pack("v") + preview + postscript + trailing
  end

  def run_cli(argv)
    previous_stdout = $stdout
    previous_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    code = Claricle::Cli::Runner.run(argv, output: $stderr)
    [code, $stdout.string]
  ensure
    $stdout = previous_stdout
    $stderr = previous_stderr
  end

  def in_workspace(files, &block)
    Dir.mktmpdir do |dir|
      files.each { |name, source| File.binwrite(File.join(dir, name), source) }
      Dir.chdir(dir, &block)
    end
  end

  describe "valid programs" do
    it "returns a valid report for a valid PS file" do
      path = fixture("plain.ps")
      report = Claricle::Image.from_path(path).conformance_report

      expect(report).to have_attributes(
        source_path: path, format: "ps", profile: "postscript-level-3",
        valid: :yes, issues: [], validator_version: Eikogram::Ps::VERSION
      )
    end

    it "returns a valid report for a valid EPS file, at the level its header declares" do
      path = fixture("basic.eps")
      report = Claricle::Image.from_path(path).conformance_report

      expect(report).to have_attributes(
        source_path: path, format: "eps", profile: "postscript-level-2",
        valid: :yes, issues: [], validator_version: Eikogram::Ps::VERSION
      )
    end

    it "conforms a content-born image through a temporary path" do
      report = report_for(File.binread(fixture("plain.ps")))

      expect(report).to have_attributes(format: "ps", valid: :yes, issues: [])
    end

    it "validates a DOS binary-preview EPS by its declared PostScript section" do
      wrapped = binary_eps(File.binread(fixture("basic.eps")))
      report = report_for(wrapped, format: :eps)

      expect(report).to have_attributes(profile: "postscript-level-2", valid: :yes, issues: [])
    end

    it "reports a DOS binary EPS whose declared range is outside the file as nonconformant" do
      zeroed = File.binread(fixture("zeroed_wrapper.eps"))
      report = report_for(zeroed, format: :eps)

      expect(report).to have_attributes(profile: "postscript-level-3", valid: :no)
      expect(report.issues).to contain_exactly(
        have_attributes(severity: "error", code: "postscript.grammar.syntax",
                        message: /EPS binary wrapper/)
      )
    end
  end

  describe "grammar diagnostics" do
    let(:source) { ps_source("%%EndComments\n{ 1 2 add") }

    it "reports invalid grammar as a nonconformant error" do
      report = report_for(source)

      expect(report).to have_attributes(profile: "postscript-level-3", valid: :no)
      issue = report.issues.first
      expect(issue).to have_attributes(severity: "error", code: "postscript.grammar.syntax")
      expect(issue.message).to match(/Failed to match|unbalanced procedure braces/)
    end

    it "maps the lens diagnostic's severity, code, message and position" do
      diagnostic = Eikogram::Ps.validate(source).diagnostics.first
      issue = report_for(source).issues.first

      expect(issue).to have_attributes(
        severity: diagnostic.severity,
        code: diagnostic.requirement_id,
        message: diagnostic.message,
        location: have_attributes(
          line: diagnostic.context["line"],
          column: diagnostic.context["column"],
          byte_offset: diagnostic.context["offset"]
        )
      )
    end
  end

  describe "language-level diagnostics" do
    let(:source) { ps_source("%%LanguageLevel: 1\n%%EndComments\nsetpagedevice") }

    it "reports an operator above the target level, with no location" do
      report = report_for(source)

      expect(report).to have_attributes(profile: "postscript-level-1", valid: :no)
      expect(report.issues).to contain_exactly(
        have_attributes(
          severity: "error", code: "postscript.level.operator-available",
          message: "setpagedevice is Level 2; this program targets Level 1",
          location: nil
        )
      )
    end

    it "accepts the operator when a profile selects a higher target level" do
      report = report_for(source, profile: :"postscript-level-2")

      expect(report).to have_attributes(profile: "postscript-level-2", valid: :yes, issues: [])
    end

    it "rejects a level-3 operator when a profile selects level 2, even if the header says 3" do
      level3 = ps_source("%%LanguageLevel: 3\n%%EndComments\nshfill")

      expect(report_for(level3))
        .to have_attributes(profile: "postscript-level-3", valid: :yes, issues: [])

      report = report_for(level3, profile: :"postscript-level-2")

      expect(report).to have_attributes(profile: "postscript-level-2", valid: :no)
      expect(report.issues).to contain_exactly(
        have_attributes(code: "postscript.level.operator-available",
                        message: "shfill is Level 3; this program targets Level 2")
      )
    end
  end

  describe "unknown-name diagnostics" do
    it "reports an unknown name as a warning, leaving the report suspicious" do
      report = report_for(ps_source("%%EndComments\n1 2 frobnicate"))

      expect(report).to have_attributes(profile: "postscript-level-3", valid: :suspicious)
      expect(report.issues).to contain_exactly(
        have_attributes(
          severity: "warning", code: "postscript.vocabulary.known-name",
          message: "Unknown name: frobnicate", location: nil
        )
      )
    end
  end

  describe "profiles" do
    it "declares the three language-level profiles" do
      expect(Claricle.const_get(:Handlers).const_get(:Postscript).supported_profiles)
        .to eq(%i[postscript-level-1 postscript-level-2 postscript-level-3])
    end

    it "accepts each profile through the public API and records it" do
      path = fixture("plain.ps")

      %w[postscript-level-1 postscript-level-2 postscript-level-3].each do |profile|
        expect(Claricle.conformance_report(path, profile: profile).profile).to eq(profile)
      end
    end

    it "refuses a level for a PostScript profile, which carries its level in its name" do
      expect { Claricle.conformance_report(fixture("plain.ps"), profile: "postscript-level-1", level: "1") }
        .to raise_error(Claricle::InvocationError, /postscript-level-1 does not take a level/)
    end

    it "refuses a level without a profile" do
      expect { Claricle.conformance_report(fixture("plain.ps"), level: "1") }
        .to raise_error(Claricle::InvocationError, /level requires a profile/)
    end

    it "refuses a profile another format defines" do
      expect { Claricle.conformance_report(fixture("plain.ps"), profile: "pdf_a") }
        .to raise_error(Claricle::UnsupportedProfile, /:ps does not define profile "pdf_a"/)
    end

    it "answers the conform? predicate from the report's verdict" do
      expect(Claricle.conform?(fixture("basic.eps"))).to be(true)
      expect(Claricle.conform?(fixture("plain.ps"))).to be(true)

      in_workspace("a.ps" => ps_source("%%EndComments\n{ 1 2 add")) do
        expect(Claricle.conform?("a.ps")).to be(false)
      end
    end
  end

  describe "the CLI conform command" do
    it "exits 0 for valid PS and EPS files" do
      valid_ps = File.binread(fixture("plain.ps"))
      valid_eps = File.binread(fixture("basic.eps"))

      in_workspace("a.ps" => valid_ps, "b.eps" => valid_eps) do
        expect(run_cli(%w[conform a.ps])).to eq([0, "a.ps: yes\n"])
        expect(run_cli(%w[conform b.eps])).to eq([0, "b.eps: yes\n"])
      end
    end

    it "exits 1 for invalid grammar in PS and EPS files" do
      invalid_ps = ps_source("%%EndComments\n{ 1 2 add")
      invalid_eps = ps_source("%%EndComments\n{ 1 2 add", header: "%!PS-Adobe-3.0 EPSF-3.0")

      in_workspace("a.ps" => invalid_ps, "b.eps" => invalid_eps) do
        code, printed = run_cli(%w[conform a.ps])
        expect(code).to eq(1)
        expect(printed).to include("a.ps: no")
        expect(printed).to include("postscript.grammar.syntax")
        expect(run_cli(%w[conform b.eps]).first).to eq(1)
      end
    end

    it "selects the target level through --profile" do
      source = ps_source("%%LanguageLevel: 3\n%%EndComments\nshfill")

      in_workspace("a.ps" => source) do
        expect(run_cli(%w[conform a.ps]).first).to eq(0)
        expect(run_cli(%w[conform a.ps --profile postscript-level-3]).first).to eq(0)
        expect(run_cli(%w[conform a.ps --profile postscript-level-2]).first).to eq(1)
      end
    end

    it "treats an unknown name as passing non-strict and failing under --strict" do
      source = ps_source("%%EndComments\n1 2 frobnicate")

      in_workspace("a.ps" => source) do
        expect(run_cli(%w[conform a.ps]).first).to eq(0)
        expect(run_cli(%w[conform a.ps --strict]).first).to eq(1)
      end
    end

    it "exits 3 for a format nothing conforms" do
      wmf = File.binread(detector_fixture("std.wmf"))

      in_workspace("a.wmf" => wmf) do
        expect(run_cli(%w[conform a.wmf]).first).to eq(3)
      end
    end
  end
end
