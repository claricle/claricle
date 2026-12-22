# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Mapped canonical Arc translation" do
  let(:source) { Claricle::Emfsvg::SpecSupport::FixturePath.read_fixture("emfsvg_golden", "EA-test-file-004.svg") }

  it "preserves the full frozen SVG and both native Arc records" do
    bytes = Claricle::Emfsvg.from_svg(source)
    parsed = Eikogram::Emf.parse(bytes)
    expect(parsed.errors).to be_empty
    expect(parsed.records.map(&:wire).grep(Eikogram::Emf::Emr::Binary::Records::Arc).size).to eq(2)
    expect(Claricle::Emfsvg.from_bytes(bytes).b).to eq(source)
  end

  it "restores mapping before a subsequent ordinary line" do
    svg = source.sub(%r{</g>\s*</svg>},
                     '<line x1="10" y1="20" x2="30" y2="40" stroke="red"/></g></svg>')
    round_trip = Claricle::Emfsvg.from_bytes(Claricle::Emfsvg.from_svg(svg))
    expect(round_trip).to include("M 10.0000,20.0000 L 30.0000,40.0000 ")
  end
end
