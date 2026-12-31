# frozen_string_literal: true

require "rexml/document"

RSpec.describe Claricle::Emfsvg::SvgBuilder, "XML-illegal characters" do
  let(:seed) { 20_261_224 }
  let(:cases) { 600 }
  let(:illegal) do
    chars = [*(0x00..0x08), 0x0B, 0x0C, *(0x0E..0x1F), 0xFFFE, 0xFFFF].map { |cp| [cp].pack("U") }
    # Lone surrogates (U+D800, U+DBFF, U+DC00, U+DFFF) as UTF-8-style byte sequences.
    surrogates = ["\xED\xA0\x80", "\xED\xAF\xBF", "\xED\xB0\x80", "\xED\xBF\xBF"].map do |bytes|
      (+bytes).force_encoding("UTF-8")
    end
    chars + surrogates
  end
  let(:legal) { ["a", "Z", " ", "\t", "\n", "\r", "&", "<", ">", '"', "]]>", "é", "日", "\u{1F600}"] }

  def random_string(rng)
    Array.new(rng.rand(0..24)) { rng.rand < 0.5 ? illegal.sample(random: rng) : legal.sample(random: rng) }.join
  end

  def parses?(xml)
    REXML::Document.new(xml)
    true
  rescue REXML::ParseException
    false
  end

  def build(rng)
    str = random_string(rng)
    b = described_class.new
    b.raw("<svg>")
    b.tag("text", { "data-x" => str }) { b.text(str) }
    b.cdata(random_string(rng))
    b.raw("</svg>")
    [b.to_s.dup.force_encoding("UTF-8"), str]
  end

  it "produces well-formed XML for 600 seeded random inputs" do
    rng = Random.new(seed)
    cases.times do |i|
      xml, str = build(rng)
      expect(parses?(xml)).to be(true), "case #{i} failed for #{str.inspect}: #{xml.inspect}"
    end
  end

  it "strips illegal characters and keeps legal ones" do
    b = described_class.new
    b.text("a\u0000b\u000Fc\td\u{FFFE}e\u{FFFF}f\n")
    expect(b.to_s).to eq("abc\tdef\n".b)
  end

  it "strips lone surrogate byte sequences without raising" do
    b = described_class.new
    b.text((+"x\xED\xA0\x80y").force_encoding("UTF-8"))
    expect(b.to_s).to eq("xy".b)
  end

  it "strips from attributes and CDATA" do
    b = described_class.new
    b.tag("a", { "k" => "v\u0001\"" }, single: true)
    b.cdata("\u000F")
    expect(b.to_s).to eq("<a k=\"v&quot;\"/><![CDATA[]]>".b)
  end

  it "counts the budget on the stripped value" do
    b = described_class.new(max_output_bytes: 5)
    expect { b.text("abc\u0001\u0001\u0001\u0001\u0001") }.not_to raise_error
  end
end
