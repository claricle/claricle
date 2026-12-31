# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Concurrent clip-path IDs" do
  it "renders a clip-heavy corpus fixture byte-identically in four threads" do
    # Use the committed corpus artifact so this spec can run on its own.
    path = Claricle::Emfsvg::SpecSupport::FixturePath.fixture("emfsvg_golden", "test-150.svg")
    bytes = Claricle::Emfsvg.from_svg_file(path)
    expected = Claricle::Emfsvg.from_bytes(bytes)
    expect(expected.scan("<clipPath").size).to eq(43)

    # Construct every renderer before releasing any thread: a global reset
    # cannot hide interference even if the VM runs the renders serially.
    renderers = Array.new(4) do
      Claricle::Emfsvg::Renderer.new(Eikogram::Emf.parse(bytes), Claricle::Emfsvg::Options.new)
    end
    start = Queue.new
    threads = renderers.map do |renderer|
      Thread.new do
        start.pop
        renderer.call
      end
    end
    4.times { start << true }
    results = threads.map(&:value)

    results.each_with_index do |svg, index|
      expect(svg.b == expected.b).to be(true), "Thread #{index} differed from the single-threaded SVG"
    end
  end
end

RSpec.describe Claricle::Emfsvg::BsdRand do
  it "preserves all 5000 seed-1 values and exhaustion behaviour" do
    expected = File.readlines(described_class::SEQUENCE_PATH, chomp: true).map(&:to_i)
    generator = described_class.new

    expect(expected.size).to eq(5000)
    expect(expected.first(3)).to eq([16_807, 282_475_249, 1_622_650_073])
    expect(Array.new(5000) { generator.next }).to eq(expected)
    expect(generator.next).to be_nil
  end

  it "advances and resets each instance independently" do
    first = described_class.new
    expect(first.next).to eq(16_807)
    second = described_class.new
    expect(first.next).to eq(282_475_249)
    expect(second.next).to eq(16_807)

    first.reset
    expect(first.next).to eq(16_807)
    expect(second.next).to eq(282_475_249)
  end
end
