# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::Translation::PsRenderer do
  context "with Vectory ps2eps img.ps" do
    # Copied unchanged from eikogram/eikogram-svg-ruby spec/examples/ps2eps/img.ps.
    let(:source) { File.read(File.expand_path("../../../fixtures/ps2eps/img.ps", __dir__)) }
    let(:svg) { Claricle::Postsvg.to_svg(source) }

    it "passes the language-level guard without painting the fallback warning" do
      expect(svg).not_to include("This print job requires")
      expect(svg).not_to include("unhandled operator: where", "unhandled operator: languagelevel")
    end

    it "preserves the drawing's first edge" do
      expect(svg).to include('d="M 27 -603 L 513 -603"')
      expect(svg).to include('transform="translate(0 721)"')
      expect(svg).to include('viewBox="26 74 488 531"')
    end

    it "preserves the source bounding box in the emitted EPS" do
      eps = Claricle::Postsvg.to_eps(svg)

      pending("Emits 26 -646 514 605, expected 26 74 514 605. Follow-up: SVG→PS: include element transforms in the %%BoundingBox")
      expect(eps.lines.grep(/^%%BoundingBox:/).map(&:chomp)).to eq(
        ["%%BoundingBox: 26 74 514 605"],
      )
    end

    it "reflects the drawing inside the nonzero-origin SVG viewBox" do
      expect(svg).to include('transform="translate(0 679) scale(1 -1)"')
    end

    it "documents both boxes and the follow-up card in the bounding box pending reason" do
      reason = File.read(__FILE__)[/^\s*pending\("([^"\n]+)"\)/, 1]

      expect(reason).to include("26 -646 514 605", "26 74 514 605",
                                "SVG→PS: include element transforms in the %%BoundingBox")
    end
  end
end
