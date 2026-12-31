# frozen_string_literal: true

require "spec_helper"
require "yaml"

RSpec.describe "round-trip emitted PostScript goldens" do # rubocop:disable RSpec/DescribeClass
  let(:root) { File.expand_path("../../fixtures/round_trip", __dir__) }
  # The Title line names this gem's version, so a release bump would otherwise
  # invalidate every golden. It is stripped for the byte comparison and asserted
  # exactly below, so the goldens pin the emitted program rather than the
  # version that emitted it.
  let(:title_line) { /^(%%Title: Translated by Claricle::Postsvg ).*$/ }
  # The Creator line names the `eikogram-ps` gem that serializes the
  # program. Its default creator is version-free, so the line is stable
  # across dependency bumps and is pinned verbatim by the byte comparison.
  # Asserting it separately keeps a reintroduced version from surfacing as
  # an opaque whole-file diff.
  let(:creator_line) { /^%%Creator: #{Regexp.escape(creator)}$/ }
  let(:creator) { Eikogram::Ps::Serializer::DEFAULT_CREATOR }

  def without_versions(ps)
    ps.sub(title_line, '\\1X')
  end

  manifest_root = File.expand_path("../../fixtures/round_trip", __dir__)
  entries = YAML.safe_load_file(File.join(manifest_root, "manifest.yml")).fetch("fixtures")

  formats = %w[ps eps]

  entries.each do |entry|
    formats.each do |ext|
      it "#{entry.fetch('file')} (#{ext})", :round_trip do
        svg_path = File.join(root, entry.fetch("file"))
        golden_path = svg_path.sub(/\.svg\z/, ".#{ext}.golden")

        expect(File).to exist(golden_path)
        expected = File.binread(golden_path)
        svg = File.read(svg_path)
        first = Claricle::Postsvg.public_send(:"to_#{ext}", svg).b
        second = Claricle::Postsvg.public_send(:"to_#{ext}", svg).b

        expect(second).to eq(first)
        [first, second].each do |actual|
          expect(without_versions(actual)).to eq(without_versions(expected))
          expect(actual[title_line]).to eq(
            "%%Title: Translated by Claricle::Postsvg #{Claricle::Postsvg::VERSION}",
          )
          expect(actual[creator_line]).to eq("%%Creator: #{creator}")
        end
      end
    end
  end
end
