# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "rbconfig"

RSpec.describe Claricle::Emfsvg::Coverage do
  let(:records) { Eikogram::Emf::Emr::Binary::Records }

  def metafile(*classes)
    Eikogram::Emf::Model::Metafile.new(
      format: :emf, header: nil,
      records: classes.map { |klass| Eikogram::Emf::Model::Emr::Records::WireAdapter.build(klass) }
    )
  end

  it "counts handled and unhandled wire classes across metafiles" do
    files = [metafile(records::SaveDc, records::SaveDc, records::FlattenPath),
             metafile(records::Eof, records::FlattenPath)]

    expect(described_class.call(files)).to eq(
      "handled" => { records::Eof.name => 1, records::SaveDc.name => 2 },
      "unhandled" => { records::FlattenPath.name => 2 }
    )
  end

  it "returns empty groups for an empty corpus" do
    expect(described_class.call([])).to eq("handled" => {}, "unhandled" => {})
  end

  it "reads wire classes without materializing lazy record wires" do
    file = metafile(records::SaveDc)
    file.each { |record| expect(record).not_to receive(:wire) }

    expect(described_class.call([file]).fetch("handled")).to eq(records::SaveDc.name => 1)
  end

  it "sorts keys and produces identical JSON regardless of corpus order" do
    files = [metafile(records::SaveDc), metafile(records::Eof)]
    report = described_class.call(files)

    expect(report.keys).to eq(report.keys.sort)
    expect(report.fetch("handled").keys).to eq(report.fetch("handled").keys.sort)
    expect(described_class.render(report)).to eq(described_class.render(described_class.call(files.reverse)))
  end

  it "renders pretty JSON with a trailing newline" do
    rendered = described_class.render("handled" => {}, "unhandled" => {})

    expect(rendered).to end_with("}\n")
    expect(JSON.parse(rendered)).to eq("handled" => {}, "unhandled" => {})
  end

  it "renders the same bytes twice for the same files" do
    path = File.expand_path("../../fixtures/image1.emf", __dir__)

    first = described_class.render_files([path])
    expect(described_class.render_files([path])).to eq(first)
    expect(JSON.parse(first).fetch("handled")).to include(records::Eof.name => 1)
  end

  describe "coverage:report" do
    let(:project_root) { File.expand_path("../../..", __dir__) }
    let(:report_path) { File.join(project_root, described_class::REPORT_PATH) }

    def run_report(environment)
      Open3.capture3(environment, RbConfig.ruby, "-S", "rake", "coverage:report", chdir: project_root)
    end

    it "requires the explicit pinned corpus even when the legacy variable is set" do
      original = File.binread(report_path)
      _output, error, status = run_report("EMF_FIXTURE_ROOT" => nil, "EMF_CORPUS_DIR" => project_root)

      expect(status.success?).to be(false)
      expect(error).to include("set EMF_FIXTURE_ROOT to the pinned external emf checkout")
      expect(File.binread(report_path)).to eq(original)
    end

    it "rejects a checkout at a different revision before writing the report" do
      original = File.binread(report_path)
      _output, error, status = run_report("EMF_FIXTURE_ROOT" => project_root)

      expect(status.success?).to be(false)
      expect(error).to include("corpus revision", "differs from")
      expect(File.binread(report_path)).to eq(original)
    end
  end
end
