# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/parity_corpus"
require_relative "../../../scripts/support/font_qualification"

# Byte determinism of the canonical serialization described in
# docs/canonical_svg.adoc. Two conversions of the same input must produce the
# same bytes, and the bytes must carry no time, host or path data.
RSpec.describe "canonical serialization" do
  months = "Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec"
  # Shapes a generator could leak: calendar dates (with or without a time),
  # clock times and dates written with month names.
  time_patterns = {
    "numeric date" => %r{(?<![\d.])\d{4}([-/.])\d{1,2}\1\d{1,2}(?![\d.])},
    "clock time" => /(?<!\d)\d{1,2}:\d{2}:\d{2}(?!\d)/,
    "month-name date" => /\b(?:#{months})[a-z]*\.? +\d{1,2},? +\d{4}\b|\b\d{1,2} +(?:#{months})[a-z]*\.? +\d{4}\b/
  }.freeze
  # The renderer writes a slash only in tag delimiters, the SVG and XLink
  # namespace URLs and base64 image data. Once those are blanked, any slash
  # left is part of a path: `/input.emf`, `/Build Files/input.emf`, a URL.
  # Drive-letter paths, UNC shares and file URLs are matched as well.
  path_patterns = {
    "absolute POSIX path" => %r{/},
    "Windows drive path" => %r{(?<!\w)[A-Za-z]:[\\/]},
    "UNC path" => /\\\\[\w.-]+\\/,
    "file URL" => /file:/
  }.freeze
  leak_patterns = time_patterns.merge(path_patterns).freeze

  namespaces = %w[http://www.w3.org/2000/svg http://www.w3.org/1999/xlink].freeze
  # Text content comes from the document, not from the renderer: a drawing may
  # show a date or a path. Image data is base64 and may contain "/". Only the
  # text content, the base64 alphabet after a renderer image prefix, the
  # namespace URLs and tag delimiters are blanked; anything else in the same
  # attribute (a parameter, a fragment, another data URL) is still scanned.
  scannable = lambda do |svg|
    svg.scrub
       .gsub(%r{(<text\b[^>]*>).*?</text>}m, '\1</text>')
       .gsub(%r{data:image/(?:png|jpe?g);base64,[A-Za-z0-9+/]*=*}, "data:")
       .gsub(Regexp.union(namespaces), "ns:")
       .gsub(%r{</|/>}, "")
  end

  describe "leak patterns" do
    leaks = {
      "2026-12-28" => "numeric date",
      "2026/12/28" => "numeric date",
      "2026-12-28T10:15:00Z" => "numeric date",
      "10:15:00" => "clock time",
      "Mon, 28 Dec 2026" => "month-name date",
      "December 28, 2026" => "month-name date",
      "/opt/build/input.emf" => "absolute POSIX path",
      "/root/input.emf" => "absolute POSIX path",
      "/Users/me/input.emf" => "absolute POSIX path",
      "/input.emf" => "absolute POSIX path",
      "/Build Files/input.emf" => "absolute POSIX path",
      "C:/work/input.emf" => "Windows drive path",
      'C:\\work\\input.emf' => "Windows drive path",
      '\\\\host\\share\\input.emf' => "UNC path",
      "file:///tmp/input.emf" => "file URL"
    }

    leaks.each do |sample, label|
      it "catches #{sample} as a #{label} in an attribute" do
        svg = %(<svg xmlns="http://www.w3.org/2000/svg"><desc id="#{sample}"/></svg>)
        expect(scannable.call(svg)).to match(leak_patterns.fetch(label))
      end
    end

    {
      "a date after the base64 data" => ["data:image/png;base64,AAAA;created=2026-12-28", "numeric date"],
      "a path fragment after the base64 data" => ["data:image/png;base64,AAAA#/opt/build/input.emf",
                                                  "absolute POSIX path"],
      "a non-image data URL" => ["data:text/plain,/input.emf", "absolute POSIX path"],
      "a sibling attribute of an image" => ["data:image/png;base64,AAAA\" data-source=\"/input.emf",
                                            "absolute POSIX path"]
    }.each do |where, (href, label)|
      it "catches a #{label} in #{where}" do
        svg = %(<svg xmlns="http://www.w3.org/2000/svg"><image xlink:href="#{href}" /></svg>)
        expect(scannable.call(svg)).to match(leak_patterns.fetch(label))
      end
    end

    it "accepts ordinary renderer output" do
      svg = <<~SVG
        <?xml version="1.0"  encoding="UTF-8" standalone="no"?>
        <svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="459.0437" height="-12.5000">
        <clipPath id="clip-16807"><path d="M -1.0000,2.0000 L 3.5000,4.0000 Z" /></clipPath>
        <path clip-path="url(#clip-16807)" d="M 2026.0000,12.0000 L 28.0000,10.0000 Z" style ="white-space:pre;" fill="#ff0000"/>
        <image xlink:href="data:image/png;base64,AAA/opt/build+inputAA==" />
        <text x="1.0000"><![CDATA[Printed 2026-12-28 10:15:00 from C:\\work\\input.emf]]></text>
        </svg>
      SVG
      leak_patterns.each_value { |pattern| expect(scannable.call(svg)).not_to match(pattern) }
    end

    it "finds no leak in the committed golden SVGs" do
      paths = Dir.glob(File.expand_path("../../fixtures/{golden,emfsvg_golden}/*.svg", __dir__))
      expect(paths).not_to be_empty
      hits = paths.flat_map do |path|
        text = scannable.call(File.binread(path))
        leak_patterns.filter_map { |label, pattern| "#{File.basename(path)}: #{label}" if pattern.match?(text) }
      end
      expect(hits).to eq([])
    end
  end

  describe "EMF to SVG over the parity corpus" do
    corpus_ready = ENV.key?("EMF_FIXTURE_ROOT")
    emf_paths = corpus_ready ? Claricle::Emfsvg::SpecSupport::ParityCorpus.new.source_paths : []
    # Determinism does not depend on which fonts are installed, so the
    # qualified font set is used when CI provides it and is optional otherwise.
    font_provider = ENV.key?("EMFSVG_FONT_CONTRACT") ? FontQualification.for_corpus.font_provider : nil

    # The corpus is external test data. A missing corpus must fail loudly, but
    # only this example, so the file still loads without it.
    it "needs EMF_FIXTURE_ROOT to cover the corpus" do
      skip "corpus not configured (EMF_FIXTURE_ROOT unset)" unless corpus_ready

      expect(emf_paths).not_to be_empty
    end

    emf_paths.each do |emf|
      name = File.basename(emf, ".emf")

      context name do
        let(:first) { Claricle::Emfsvg.from_file(emf, font_provider: font_provider) }

        it "converts to identical bytes twice" do
          second = Claricle::Emfsvg.from_file(emf, font_provider: font_provider)
          expect(second.b == first.b).to be(true)
        end

        leak_patterns.each do |label, pattern|
          it "carries no #{label}" do
            expect(scannable.call(first)).not_to match(pattern)
          end
        end
      end
    end
  end

  # The <path> rows of the attribute-order table in docs/canonical_svg.adoc.
  describe "documented path attribute order" do
    records = Eikogram::Emf::Emr::Binary::Records
    attrs = "stroke=\"#112233\" stroke-width=\"2\" fill=\"#445566\""

    # Round-trips one SVG path through EMF, checks the expected record carried
    # it, and returns the re-rendered <path> line.
    def render(body, record)
      svg = %(<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">#{body}</svg>)
      bytes = Claricle::Emfsvg.from_svg(svg)
      expect(Eikogram::Emf.parse(bytes).records.map(&:wire).grep(record).size).to eq(1)
      Claricle::Emfsvg.from_bytes(bytes).lines.find { |line| line.start_with?("<path ") }.strip
    end

    def expect_order(line, *names)
      positions = names.map { |name| line.index(" #{name}=") }
      expect(positions).to all(be_an(Integer))
      expect(positions).to eq(positions.sort)
    end

    it "writes Polygon stroke before fill" do
      line = render(%(<path d="M 1,1 L 9,1 L 9,9 Z" #{attrs}/>), records::Polygon)
      expect_order(line, "d", "stroke", "fill")
    end

    it "writes PolyPolygon fill before stroke" do
      line = render(%(<path d="M 1,1 L 9,1 L 9,9 Z M 20,20 L 29,20 L 29,29 Z" #{attrs}/>), records::PolyPolygon)
      expect_order(line, "d", "fill", "stroke")
    end

    it "writes PolyPolyline stroke then an unconditional fill=\"none\" with no stroke fallback" do
      line = render(%(<path d="M 1,1 L 9,1 L 9,9 M 20,20 L 29,20 L 29,29" stroke="#112233" fill="none"/>),
                    records::PolyPolyline)
      expect_order(line, "d", "stroke", "fill")
      expect(line).to end_with(%(fill="none" />))
      expect(line).not_to include(%(stroke="none"))
    end

    it "writes a solid-fill BitBlt as style then d with no clip, stroke or fallback" do
      solid = '<path style="fill:#12ab34" d="M -5.0000,7.0000 L 18.0000,7.0000 L 18.0000,20.0000 ' \
              'L -5.0000,20.0000 Z" />'
      line = render(solid, records::BitBlt)
      expect(line).to start_with('<path style="fill:#12ab34" d="')
      expect(line).not_to match(/clip-path=|stroke|fill="none"/)
    end
  end

  describe "SVG to EMF over the emfsvg_golden SVGs" do
    svg_paths = Dir.glob(File.expand_path("../../fixtures/emfsvg_golden/*.svg", __dir__))

    it "finds the committed SVG fixtures" do
      expect(svg_paths).not_to be_empty
    end

    svg_paths.each do |svg|
      it "serializes #{File.basename(svg)} to identical EMF bytes twice" do
        source = File.binread(svg)
        first = Claricle::Emfsvg.from_svg(source)
        second = Claricle::Emfsvg.from_svg(source)
        expect(second.b == first.b).to be(true)
      end
    end
  end
end
