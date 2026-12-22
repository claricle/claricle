# frozen_string_literal: true

require "spec_helper"
require "digest"
require "yaml"

RSpec.describe "canonical SVG goldens", :canonical do # rubocop:disable RSpec/DescribeClass
  let(:manifest) do
    YAML.safe_load_file(fixture_path("canonical_svg/manifest.yml")).fetch("fixtures")
  end

  it "lists the entire forward corpus in path order" do
    paths = Dir.glob("{ps2svg/new_tests/*.ps,round_trip/**/*.ps.golden}",
                     base: fixture_path(""))

    expect(manifest.keys).to eq(paths.sort)
  end

  it "has exactly the SVG golden files named in the manifest" do
    paths = Dir.glob("**/*.svg.golden", base: fixture_path("canonical_svg"))

    expect(paths).to match_array(manifest.values.filter_map { |entry| entry["golden"] })
  end

  manifest_path = File.expand_path("../../fixtures/canonical_svg/manifest.yml", __dir__)
  entries = YAML.safe_load_file(manifest_path).fetch("fixtures")

  entries.each do |path, entry|
    context path do
      let(:source) { read_fixture(path) }

      case entry.fetch("status")
      when "ok"
        it "matches the pinned SVG bytes and SHA-256 on two conversions" do
          expected = File.binread(fixture_path("canonical_svg/#{entry.fetch('golden')}"))
          outputs = Array.new(2) { Claricle::Postsvg.to_svg(source).b }

          expect(outputs).to eq([expected, expected])
          expect(Digest::SHA256.hexdigest(expected)).to eq(entry.fetch("sha256"))
        end
      when "error"
        it "raises the pinned conversion error" do
          expect { Claricle::Postsvg.to_svg(source) }.to raise_error(Claricle::Postsvg::Error) do |error|
            expect(entry).to eq("status" => "error", "class" => error.class.name,
                                "message" => error.message)
          end
        end
      else
        raise ArgumentError, "Unknown canonical fixture status for #{path}"
      end
    end
  end

  it "starts ID numbering at one in each fresh SVG builder" do
    source = read_fixture("ps2svg/new_tests/12_full_feature_test.ps")
    renderers = Array.new(2) do
      Claricle::Postsvg::Renderer.new(Eikogram::Postscript::Source.parse(source), Claricle::Postsvg::Options.new)
    end
    first, second = renderers
    outputs = renderers.map(&:call)

    expect(first.builder).not_to equal(second.builder)
    expect(outputs.first).to include('id="clip1"')
    expect(outputs.last).to eq(outputs.first)
  end
end
