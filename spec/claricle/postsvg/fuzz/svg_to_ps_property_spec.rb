# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe "seeded SVG to PS properties" do # rubocop:disable RSpec/DescribeClass
  around do |example|
    Timeout.timeout(15) { example.run }
  end

  # Returns the PS from both entry points, or the typed errors they raised.
  # Any non-Claricle::Postsvg::Error propagates; the seed and source are printed first.
  def convert(svg, label)
    %i[to_ps to_ps_with_ledger].map do |entry|
      result = begin
        Claricle::Postsvg.public_send(entry, svg)
      rescue Claricle::Postsvg::Error => e
        next e
      end
      if entry == :to_ps_with_ledger
        expect(result.last).to be_a(Claricle::Postsvg::Ledger)
        result = result.first
      end
      expect(result).to be_a(String).and include("%!PS")
      result
    ensure
      warn "#{entry} #{label} source=#{svg.inspect}" if $!
    end
  end

  # A typed error must replay as the same class and message; a String must
  # replay byte for byte.
  def expect_identical_replay(svg, label)
    first = convert(svg, label)
    again = convert(svg, "#{label} replay")
    first.zip(again).each do |a, b|
      if a.is_a?(Claricle::Postsvg::Error)
        expect(b).to be_a(a.class)
        expect(b.message).to eq(a.message)
      else
        expect(b.b).to eq(a.b)
      end
    end
  end

  context "with a document that raises a typed error" do
    let(:svg) do
      '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">' \
        '<polygon points="1,2 3"/></svg>'
    end

    it "raises the same typed error on repeated calls" do
      expect(convert(svg, "odd polygon").first).to be_a(Claricle::Postsvg::TranslationError)
      expect_identical_replay(svg, "odd polygon")
    end
  end

  # Replay with: bundle exec rspec spec/claricle/postsvg/fuzz/svg_to_ps_property_spec.rb -e 'with seed=7 '
  (0...20).each do |seed|
    context "with seed=#{seed}" do
      let(:svg) { Fuzz::SvgDocumentGenerator.call(seed: seed) }
      let(:malformed) { Fuzz::SvgDocumentGenerator.call(seed: seed, malformed: true) }

      it "replays the same document" do
        expect(Fuzz::SvgDocumentGenerator.call(seed: seed)).to eq(svg)
      end

      it "returns PostScript or a typed error for valid input" do
        expect(convert(svg, "seed=#{seed}")).to all(be_a(String).or(be_a(Claricle::Postsvg::Error)))
      end

      it "emits byte-identical PostScript on repeated calls" do
        expect_identical_replay(svg, "seed=#{seed}")
      end

      it "has an empty model diff" do
        expect(RoundTrip::Harness.call(svg)).to be_empty
      end

      it "returns PostScript or a typed error for malformed input" do
        expect(convert(malformed, "seed=#{seed} malformed")).to all(be_a(String).or(be_a(Claricle::Postsvg::Error)))
      end
    end
  end
end
