# frozen_string_literal: true

require "spec_helper"
require "yaml"

RSpec.describe "round-trip emitted PostScript goldens" do # rubocop:disable RSpec/DescribeClass
  let(:root) { File.expand_path("../../fixtures/round_trip", __dir__) }
  # The header names the emitting versions, so a version bump would
  # otherwise invalidate every golden. Two lines carry one: the Title line
  # names this gem, the Creator line the `eikogram-postscript` gem that
  # serializes the program. That dependency is resolved fresh on every CI run
  # (`~> 0.2` in the gemspec, no committed lock), so its version moves without
  # any change here. Compare both lines separately.
  let(:title_line) { /^(%%Title: Translated by Claricle::Postsvg ).*$/ }
  let(:creator_line) { /^(%%Creator: Eikogram::Postscript ).*$/ }

  # Both version lines are stripped for the byte comparison and asserted
  # exactly below, so the goldens pin the emitted program rather than the
  # versions that emitted it.
  def without_versions(ps)
    ps.sub(title_line, '\\1X').sub(creator_line, '\\1X')
  end

  manifest_root = File.expand_path("../../fixtures/round_trip", __dir__)
  entries = YAML.safe_load_file(File.join(manifest_root, "manifest.yml")).fetch("fixtures")

  entries.each do |entry|
    it entry.fetch("file"), :round_trip do
      svg_path = File.join(root, entry.fetch("file"))
      golden_path = svg_path.sub(/\.svg\z/, ".ps.golden")

      expected = File.binread(golden_path)
      actual = Claricle::Postsvg.to_ps(File.read(svg_path)).b

      expect(without_versions(actual)).to eq(without_versions(expected))
      expect(actual[title_line]).to eq(
        "%%Title: Translated by Claricle::Postsvg #{Claricle::Postsvg::VERSION}",
      )
      expect(actual[creator_line]).to eq(
        "%%Creator: Eikogram::Postscript #{Eikogram::Postscript::VERSION}",
      )
    end
  end
end
