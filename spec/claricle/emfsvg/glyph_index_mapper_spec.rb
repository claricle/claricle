# frozen_string_literal: true

require "spec_helper"
require "digest"
require "fontisan"
require "open3"
require "claricle/emfsvg/visitors"

RSpec.describe Claricle::Emfsvg::GlyphIndexMapper do
  include Claricle::Emfsvg::SpecSupport::FontQualificationFixture

  let(:font_bytes) { @font_bytes }
  let(:requests) { [] }
  let(:provider) do
    lambda do |family|
      requests << family
      font_bytes if family == "Pinned Test"
    end
  end
  let(:mapper) { described_class.new(font_provider: provider) }
  let(:font_options) { { font_family: "Pinned Test", weight: 400, italic: 0, charset: 0 } }

  around do |example|
    Dir.mktmpdir("glyph-index-font") do |directory|
      # Synthetic SFNT with a format-12 cmap; no third-party font bytes.
      font = qualification_font(File.join(directory, "pinned.ttf"),
                                { 3 => 0x0041, 9 => 0x05D0, 10 => 0x05D1, 20 => 0x1F600 })
      @font_bytes = File.binread(font.fetch("path"))
      previous_path = ENV.fetch("PATH", nil)
      begin
        ENV["PATH"] = ""
        example.run
      ensure
        ENV["PATH"] = previous_path
      end
    end
  end

  before do
    expect(Open3).not_to receive(:capture2)
    expect(Open3).not_to receive(:capture3)
    expect(Process).not_to receive(:spawn)
    expect(Kernel).not_to receive(:system)
    expect(mapper).not_to receive(:system)
    expect(mapper).not_to receive(:`)
  end

  it "maps the pinned cmap bytes without fc-match on PATH" do
    expect(ENV.fetch("PATH")).to eq("")
    expect(Digest::SHA256.hexdigest(font_bytes))
      .to eq("03950761f9a8dc3501631e5e8af470a2f79a5a30218a49dac61e8a811a8b3239")
    expect(mapper.map([3, 9, 20], **font_options)).to eq("Aא😀")
  end

  it "maps identical font bytes from binary and UTF-8 provider strings" do
    # A multibyte sequence in the table checksum makes character and byte offsets differ.
    binary = font_bytes.dup
    binary[16, 4] = "\xC2\xA2\x00\x00".b
    utf8 = binary.dup.force_encoding(Encoding::UTF_8).freeze

    [binary, utf8].each do |data|
      lookup = described_class.new(font_provider: ->(_family) { data })
      expect(lookup.map([3, 9, 20], **font_options)).to eq("Aא😀")
    end
  end

  it "reuses the parsed cmap for repeated runs of the same font" do
    2.times { expect(mapper.map([3], **font_options)).to eq("A") }
    expect(requests).to eq(["Pinned Test"])
  end

  [%w[Arial arial], %w[arial Arial]].each do |order|
    it "keeps case-sensitive provider hits and misses separate with #{order.first} first" do
      fonts = { "Arial" => font_bytes }
      lookup = lambda do |family|
        requests << family
        fonts.fetch(family)
      end
      case_sensitive = described_class.new(font_provider: lookup)
      2.times do
        results = order.to_h do |family|
          [family, case_sensitive.map([3], **font_options, font_family: family)]
        end
        expect(results).to eq("Arial" => "A", "arial" => nil)
      end
      expect(requests).to eq(order)
    end
  end

  it "keeps maps isolated between providers" do
    other = described_class.new(font_provider: ->(_family) {})
    expect(mapper.map([3], **font_options)).to eq("A")
    expect(other.map([3], **font_options)).to be_nil
  end

  [177, 178].each do |charset|
    it "reverses mapped characters for charset #{charset} before truncating at an unmapped glyph" do
      expect(mapper.map([10, 9], **font_options, charset: charset)).to eq("אב")
      expect(mapper.map([10, 9, 999], **font_options, charset: charset)).to eq("")
    end
  end

  it "truncates LTR text at the first unmapped glyph" do
    expect(mapper.map([3, 999, 9], **font_options)).to eq("A")
  end

  context "without a provider" do
    let(:mapper) { described_class.new }

    it "warns once per cached font and returns nil without launching a subprocess" do
      expect do
        2.times { expect(mapper.map([3], **font_options)).to be_nil }
      end.to output("emfsvg: cannot map glyph indices for \"Pinned Test\": no font provider\n").to_stderr
    end
  end

  [nil, "invalid font bytes"].each do |bytes|
    it "returns nil when the provider returns #{bytes.inspect}" do
      unavailable = described_class.new(font_provider: ->(_family) { bytes })
      expect(unavailable.map([3], **font_options)).to be_nil
    end
  end

  it "caches a provider failure without falling back to host fonts" do
    failing = lambda do |family|
      requests << family
      raise IOError, "font unavailable"
    end
    unavailable = described_class.new(font_provider: failing)
    2.times { expect(unavailable.map([3], **font_options)).to be_nil }
    expect(requests).to eq(["Pinned Test"])
  end

  describe "ETO_GLYPH_INDEX rendering" do
    let(:builder) { Claricle::Emfsvg::SvgBuilder.new }
    let(:dc) { Claricle::Emfsvg::DeviceContext.new }
    let(:visitor_options) { { font_provider: provider } }
    let(:visitor) do
      Claricle::Emfsvg::Visitors::EmrVisitor.new(
        builder, dc, Claricle::Emfsvg::ObjectTable.new, Claricle::Emfsvg::TransformStack.new,
        nil, false, Claricle::Emfsvg::Options.new(**visitor_options)
      )
    end
    let(:wire) do
      point = Struct.new(:x, :y).new(0, 0)
      Struct.new(:off_string, :n_chars, :f_options, :to_binary_s, :ptl_reference)
            .new(2, 3, described_class::ETO_GLYPH_INDEX, "\0\0#{[3, 9, 20].pack('v*')}", point)
    end

    before { dc.font = Claricle::Emfsvg::Font.new(face_name: "Pinned Test", height: 12, weight: 400, italic: 0, charset: 0) }

    it "renders the provider's codepoints from glyph-index text" do
      expect { visitor.visit_ext_text_out_w(wire) }.not_to output.to_stderr
      expect(builder.to_s).to include("<![CDATA[Aא😀]]>")
    end

    it "passes the provider through the public rendering options" do
      svg = <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">
          <text x="1" y="20" font-family="Pinned Test" font-size="12">abc</text>
        </svg>
      SVG
      metafile = Eikogram::Emf.parse(Claricle::Emfsvg.from_svg(svg))
      record = metafile.records.map(&:wire).grep(Eikogram::Emf::Emr::Binary::Records::ExtTextOutW).first
      record.f_options = described_class::ETO_GLYPH_INDEX
      record.trailing = [3, 9, 20].pack("v*") + record.trailing.to_s.byteslice(6..)

      expect(Claricle::Emfsvg.to_svg(metafile, font_provider: provider)).to include("<![CDATA[Aא😀]]>")
    end

    context "without a provider" do
      let(:visitor_options) { {} }

      it "warns and emits empty text instead of treating glyph IDs as Unicode" do
        expect { visitor.visit_ext_text_out_w(wire) }
          .to output("emfsvg: cannot map glyph indices for \"Pinned Test\": no font provider\n").to_stderr
        expect(builder.to_s).to include("<![CDATA[]]>")
      end
    end
  end
end
