# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Claricle::Postsvg::CLI do
  let(:lossy_ps) do
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      mystery
      newpath 0 0 moveto 10 10 lineto stroke
    PS
  end
  let(:exact_ps) do
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      newpath 0 0 moveto 10 10 lineto stroke
    PS
  end
  let(:lossy_svg) do
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">' \
      '<rect width="10" height="10" rx="2"/></svg>'
  end

  # Runs one command in-process. The streams are captured because Thor
  # resolves them when the command creates its shell.
  def run_cli(*arguments)
    stdout = StringIO.new
    stderr = StringIO.new
    original_stdout = $stdout
    original_stderr = $stderr
    status = 0
    $stdout = stdout
    $stderr = stderr
    begin
      described_class.start(arguments)
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = original_stdout
      $stderr = original_stderr
    end
    [status, stdout.string, stderr.string]
  end

  def with_input_dir(*files)
    Dir.mktmpdir do |dir|
      files.to_h.each { |name, content| File.write(File.join(dir, name), content) }
      yield dir
    end
  end

  describe "--report" do
    it "prints the report as text when the output goes to a file" do
      with_input_dir(["input.ps", lossy_ps]) do |dir|
        input = File.join(dir, "input.ps")
        output = File.join(dir, "output.svg")

        status, stdout, stderr = run_cli("convert", input, output, "--report", "text")

        expect(status).to eq(0)
        expect(stdout).to eq("ps_to_svg dropped mystery: unhandled operator\n" \
                             "Converted #{input} -> #{output} (PS/EPS -> SVG)\n")
        expect(stderr).to eq("")
      end
    end

    it "prints the report as JSON with a stable shape" do
      with_input_dir(["input.ps", lossy_ps]) do |dir|
        _status, stdout, = run_cli("convert", File.join(dir, "input.ps"),
                                   File.join(dir, "output.svg"), "--report", "json")

        report = JSON.parse(stdout.lines.first)
        expect(report.keys).to eq(%w[entries summary])
        expect(report.fetch("summary")).to eq("dropped" => 1, "approximated" => 0)
        expect(report.fetch("entries")).to eq(
          [{ "direction" => "ps_to_svg", "feature" => "mystery",
             "kind" => "dropped", "location" => "file",
             "detail" => "unhandled operator" }],
        )
      end
    end

    it "keeps the report off stdout when the conversion itself uses stdout" do
      with_input_dir(["input.ps", lossy_ps]) do |dir|
        _status, stdout, stderr = run_cli("to-svg", File.join(dir, "input.ps"),
                                          "--report", "text")

        expect(stdout).to eq(Claricle::Postsvg.to_svg(lossy_ps))
        expect(stderr).to eq("ps_to_svg dropped mystery: unhandled operator\n")
      end
    end

    it "reports the SVG to PS direction with element locations" do
      with_input_dir(["input.svg", lossy_svg]) do |dir|
        _status, stdout, = run_cli("to-ps", File.join(dir, "input.svg"),
                                   File.join(dir, "output.ps"), "--report", "text")

        expect(stdout.lines.first)
          .to eq("svg_to_ps dropped rect rx/ry (element 2): rounded corners are " \
                 "not emitted; the rectangle is square-cornered\n")
      end
    end
  end

  describe "--strict" do
    it "writes no output and exits with the documented status on a loss" do
      with_input_dir(["input.ps", lossy_ps]) do |dir|
        output = File.join(dir, "output.svg")

        status, _stdout, stderr = run_cli("convert", File.join(dir, "input.ps"),
                                          output, "--strict")

        expect(status).to eq(described_class::EXIT_STRICT_LOSS)
        expect(File.exist?(output)).to be(false)
        expect(stderr).to eq("ps_to_svg dropped mystery: unhandled operator\n")
      end
    end

    it "converts normally when no loss is recorded" do
      with_input_dir(["input.ps", exact_ps]) do |dir|
        output = File.join(dir, "output.svg")

        status, = run_cli("convert", File.join(dir, "input.ps"), output, "--strict")

        expect(status).to eq(0)
        expect(File.read(output)).to eq(Claricle::Postsvg.to_svg(exact_ps))
      end
    end

    it "fails the SVG to EPS direction on a loss" do
      with_input_dir(["input.svg", lossy_svg]) do |dir|
        output = File.join(dir, "output.eps")

        status, = run_cli("to-eps", File.join(dir, "input.svg"), output, "--strict")

        expect(status).to eq(described_class::EXIT_STRICT_LOSS)
        expect(File.exist?(output)).to be(false)
      end
    end
  end

  describe "batch" do
    it "prints one JSON object per converted file" do
      files = [["lossy.ps", lossy_ps], ["exact.ps", exact_ps]]
      with_input_dir(*files) do |dir|
        _status, stdout, = run_cli("batch", dir, "--report", "json")

        reports = JSON.parse(stdout.lines.grep(/\A\[/).first)
        expect(reports.map { |report| report.fetch("file") })
          .to eq([File.join(dir, "exact.ps"), File.join(dir, "lossy.ps")])
        expect(reports.map { |report| report.fetch("summary").fetch("dropped") })
          .to eq([0, 1])
      end
    end

    it "prints every loss under its file name" do
      with_input_dir(["lossy.ps", lossy_ps]) do |dir|
        _status, stdout, = run_cli("batch", dir, "--report", "text")

        expect(stdout).to include("#{File.join(dir, 'lossy.ps')}: 1 loss\n" \
                                  "ps_to_svg dropped mystery: unhandled operator\n")
      end
    end

    it "writes no output for a lossy file and exits with the documented status" do
      with_input_dir(["lossy.ps", lossy_ps], ["exact.ps", exact_ps]) do |dir|
        output = File.join(dir, "lossy.svg")

        status, _stdout, = run_cli("batch", dir, "--strict")

        expect(status).to eq(described_class::EXIT_STRICT_LOSS)
        expect(File.exist?(output)).to be(false)
        expect(File.exist?(File.join(dir, "exact.svg"))).to be(true)
      end
    end

    it "converts every file when no loss is recorded" do
      with_input_dir(["exact.ps", exact_ps]) do |dir|
        status, = run_cli("batch", dir, "--strict")

        expect(status).to eq(0)
        expect(File.exist?(File.join(dir, "exact.svg"))).to be(true)
      end
    end
  end

  describe "--help" do
    # Thor rewraps the long description to the terminal width, so the help
    # is compared with its whitespace normalized.
    def help_of(*command)
      _status, stdout, = run_cli("help", *command)

      stdout.gsub(/\s+/, " ")
    end

    it "documents the report and strict flags with their exit status" do
      expect(help_of("convert")).to include("--report=")
      expect(help_of("convert")).to include("--strict")
      expect(help_of("convert")).to include(
        "A conversion exits with status 0 when it succeeds, 1 when the input " \
        "file is not found, 2 when the conversion fails, and 3 when the " \
        "--strict option rejects a conversion that recorded at least one loss.",
      )
    end

    it "documents the strict status of every conversion command" do
      %w[to-svg to-ps to-eps].each do |command|
        expect(help_of(command)).to include("--strict option rejects a conversion")
      end
    end

    it "documents the strict status of the batch command" do
      expect(help_of("batch")).to include(
        "A batch run exits with status 0 when every file converts, 1 when the " \
        "input directory is not found, and 3 when --strict rejects at least one file.",
      )
    end
  end
end
