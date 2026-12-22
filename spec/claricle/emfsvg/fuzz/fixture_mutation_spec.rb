# frozen_string_literal: true

require "spec_helper"
require "English"
require "rexml/document"
require "timeout"

RSpec.describe "Seeded EMF fixture mutations" do
  seed = Integer(ENV.fetch("EMFSVG_FUZZ_SEED", "39"))
  iterations = Integer(ENV.fetch("EMFSVG_FUZZ_ITERATIONS", "32"))
  raise ArgumentError, "EMFSVG_FUZZ_ITERATIONS must be positive" unless iterations.positive?

  let(:fixture) { Claricle::Emfsvg::SpecSupport::FixturePath.read_fixture("image1.emf") }
  let(:inputs) { Claricle::Emfsvg::SpecSupport::FixtureMutations.new(fixture, seed) }

  it "replays changed fixture bytes for all four mutation kinds with the same seed" do
    replay = Claricle::Emfsvg::SpecSupport::FixtureMutations.new(fixture, seed)
    operations = Array.new(8) do
      mutation = inputs.next_case
      expect(mutation).to eq(replay.next_case)
      expect(mutation.fetch(:bytes)).not_to eq(fixture)
      mutation.fetch(:operation)
    end
    expect(operations.first(4)).to contain_exactly(:flip, :insert, :delete, :truncate)
    expect(operations.last(4)).to contain_exactly(:flip, :insert, :delete, :truncate)
  end

  it "returns SVG or a typed error for randomly mutated fixture bytes" do
    iterations.times do |index|
      mutation = inputs.next_case
      bytes = mutation.fetch(:bytes)
      label = "fixture=image1.emf seed=#{seed} case=#{index} " \
              "operation=#{mutation.fetch(:operation)} offset=#{mutation.fetch(:offset)}"
      Timeout.timeout(5) do
        svg = begin
          Claricle::Emfsvg.from_bytes(bytes)
        rescue Claricle::Emfsvg::Error, Eikogram::Emf::Error
          next
        end
        expect(svg).to be_a(String), label
        document = REXML::Document.new(svg.dup.force_encoding(Encoding::UTF_8))
        expect(document.root&.name).to eq("svg"), label
        expect(document.root.namespace).to eq("http://www.w3.org/2000/svg"), label
      end
    ensure
      warn "#{label} bytes_hex=#{bytes.unpack1('H*')}" if $ERROR_INFO && bytes
    end
  end
end
