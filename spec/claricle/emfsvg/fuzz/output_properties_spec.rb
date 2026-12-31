# frozen_string_literal: true

require "spec_helper"
require "English"
require "rexml/document"
require "timeout"

RSpec.describe "Bounded SVG output properties" do
  seed = Integer(ENV.fetch("EMFSVG_FUZZ_SEED", "39"))
  iterations = Integer(ENV.fetch("EMFSVG_FUZZ_ITERATIONS", "32"))
  raise ArgumentError, "EMFSVG_FUZZ_ITERATIONS must be positive" unless iterations.positive?

  let(:inputs) { Claricle::Emfsvg::SpecSupport::OutputInputs.new(seed) }

  before(:context) do
    # Load lazy parser/renderer code before measuring per-conversion allocations.
    Claricle::Emfsvg.from_bytes(Claricle::Emfsvg::SpecSupport::FixturePath.read_fixture("image1.emf"))
  end

  def bounded_outcome(label)
    before = GC.stat(:total_allocated_objects)
    result = Timeout.timeout(5) do
      yield
    rescue Claricle::Emfsvg::Error, Eikogram::Emf::Error => e
      e
    end
    expect(GC.stat(:total_allocated_objects) - before).to be < 250_000, label
    result
  end

  def expect_svg(svg, label)
    expect(svg).to be_a(String), label
    expect(svg.bytesize).to be < 65_536, label
    document = REXML::Document.new(svg.dup.force_encoding(Encoding::UTF_8))
    expect(document.root.name).to eq("svg"), label
    document.elements.each("//*") do |element|
      expect(element.namespace).to eq("http://www.w3.org/2000/svg"), label
    end
    document
  end

  def expect_text(bytes, text, namespace:, label:, canonical: false)
    outcome = bounded_outcome(label) { Claricle::Emfsvg.from_bytes(bytes, namespace: namespace, canonical: canonical) }
    document = expect_svg(outcome, label)
    node = REXML::XPath.first(document, "//s:text", "s" => "http://www.w3.org/2000/svg")
    expect(node).not_to be_nil, label
    expect(node.texts.map(&:value).join).to eq(text), label
    expect(document.root.namespaces["svg"]).to eq("http://www.w3.org/2000/svg"), label if namespace
  end

  it "replays exactly the same valid records and options for the same seed" do
    replay = Claricle::Emfsvg::SpecSupport::OutputInputs.new(seed)
    10.times do |index|
      expect(inputs.next_case).to eq(replay.next_case), "seed=#{seed} case=#{index}"
    end
  end

  [false, true].each do |canonical|
    it "preserves generated text and namespaces through the public byte conversion with canonical=#{canonical}" do
      iterations.times do |index|
        bytes, text, kind, namespace = inputs.next_case
        label = "seed=#{seed} case=#{index} kind=#{kind} namespace=#{namespace.inspect} text=#{text.inspect}"
        aggregate_failures(label) { expect_text(bytes, text, namespace: namespace, label: label, canonical: canonical) }
      end
    end
  end

  it "recovers the exact suffix after a lone UTF-16 surrogate within the conversion limits" do
    iterations.times do |index|
      bytes, expected, kind, namespace = inputs.next_damaged_text
      label = "seed=#{seed} case=#{index} kind=#{kind} namespace=#{namespace.inspect}"
      expect_text(bytes, expected, namespace: namespace, label: label)
    ensure
      warn "#{label} bytes_hex=#{bytes.unpack1('H*')}" if $ERROR_INFO && bytes
    end
  end

  it "rejects a fixture truncated inside its record header within the conversion limits" do
    bytes = Claricle::Emfsvg::SpecSupport::FixturePath.read_fixture("image1.emf").byteslice(0, 7)
    label = "image1.emf truncated header bytes_hex=#{bytes.unpack1('H*')}"
    outcome = bounded_outcome(label) { Claricle::Emfsvg.from_bytes(bytes) }
    expect(outcome).to be_a(Claricle::Emfsvg::ParseError), label
  end

  %i[ext_text small_text].product([nil, "svg"]).each do |kind, namespace|
    it "preserves literal CDATA delimiters in #{kind} with namespace=#{namespace.inspect}" do
      text = "before ]]> between ]]> after <&é😀"
      bytes = inputs.build(text, kind: kind)
      expect_text(bytes, text, namespace: namespace, label: "#{kind} CDATA delimiters")
    end
  end

  it "round-trips generated attribute and text values through the XML builder" do
    iterations.times do |index|
      _, text = inputs.next_case
      label = "seed=#{seed} case=#{index} value=#{text.inspect}"
      svg = bounded_outcome(label) do
        builder = Claricle::Emfsvg::SvgBuilder.new
        builder.tag("svg", { "xmlns" => "http://www.w3.org/2000/svg", "data" => text }) { builder.text(text) }
        builder.to_s
      end
      document = expect_svg(svg, label)
      expect(document.root.attributes["data"]).to eq(text), label
      expect(document.root.text).to eq(text), label
    end
  end

  ["", "invalid EMF"].each do |bytes|
    it "returns a typed parse error for #{bytes.inspect}" do
      outcome = bounded_outcome(bytes.inspect) { Claricle::Emfsvg.from_bytes(bytes) }
      expect(outcome).to be_a(Claricle::Emfsvg::ParseError)
    end
  end

  it "rejects the non-finite coordinate in image1.emf (seed=1 offset=74596 byte=00)" do
    bytes = Claricle::Emfsvg::SpecSupport::FixturePath.read_fixture("image1.emf")
    bytes.setbyte(74_596, 0)
    outcome = bounded_outcome("seed=1 offset=74596 byte=00") { Claricle::Emfsvg.from_bytes(bytes) }
    expect(outcome).to be_a(Claricle::Emfsvg::RenderError)
    expect(outcome.message).to include("finite")
  end

  [Float::INFINITY, -Float::INFINITY, Float::NAN].each do |value|
    it "rejects non-finite #{value} before appending SVG number text" do
      buffer = +"M "
      expect do
        Claricle::Emfsvg::FormatHelpers.append(buffer, value)
      end.to raise_error(Claricle::Emfsvg::RenderError, /finite/)
      expect(buffer).to eq("M ")
    end
  end

  it "rejects the existing zero-span header regression within the allocation budget" do
    bytes = Claricle::Emfsvg::SpecSupport::FixturePath.read_fixture("image1.emf")
    bytes[8, 16] = [0, 0, 0, 100].pack("l<4")
    outcome = bounded_outcome("zero header span") { Claricle::Emfsvg.from_bytes(bytes) }
    expect(outcome).to be_a(Claricle::Emfsvg::RenderError)
    expect(outcome.message).to include("finite and positive")
  end

  it "counts CDATA delimiters and multibyte text in the inclusive output budget" do
    text = "é]]>😀]]>"
    expected = "<![CDATA[é]]]]><![CDATA[>😀]]]]><![CDATA[>]]>"
    builder = Claricle::Emfsvg::SvgBuilder.new(max_output_bytes: expected.bytesize)
    expect(builder.cdata(text).to_s.b).to eq(expected.b)
    expect { builder.raw("x") }.to raise_error(Claricle::Emfsvg::ResourceLimitError)
  end

  it "rejects CDATA expansion before allocating the escaped copy" do
    text = +"]]>"
    builder = Claricle::Emfsvg::SvgBuilder.new(max_output_bytes: 26)
    expect(text).not_to receive(:gsub)
    expect { builder.cdata(text) }.to raise_error(Claricle::Emfsvg::ResourceLimitError) do |error|
      expect([error.resource, error.limit, error.actual]).to eq([:output_bytes, 26, 27])
    end
    expect(builder.to_s).to eq("")
  end
end
