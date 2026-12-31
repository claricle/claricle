# frozen_string_literal: true

require "spec_helper"
require "claricle/emfsvg/visitors"

RSpec.describe Claricle::Emfsvg::Coverage::Recorder do
  let(:records) { Eikogram::Emf::Emr::Binary::Records }
  let(:handlers) { Claricle::Emfsvg::Visitors::EmrVisitor::HANDLERS }
  let(:recorder) { described_class.new }

  describe "a handled record with its output fragment" do
    let(:polygon) { records::Polygon16.new }
    let(:fragment) { "<g transform=\"matrix(1 0 0 1 0 0)\">\n<path d=\"M 1 1 L 2 2 Z\" /></g>\n" }

    before do
      2.times { recorder.record(polygon.class, handled: handlers.key?(polygon.class), output: fragment) }
    end

    it "counts the record as seen and handled" do
      entry = recorder[records::Polygon16]
      expect([entry.seen, entry.handled, entry.unhandled]).to eq([2, 2, 0])
    end

    it "names the SVG elements emitted while it was handled" do
      expect(recorder[records::Polygon16].elements).to eq("g" => 2, "path" => 2)
    end

    it "gives a plain-data view keyed by short record name" do
      expect(recorder.to_h)
        .to eq("Polygon16" => { seen: 2, handled: 2, unhandled: 0, elements: { "g" => 2, "path" => 2 } })
    end
  end

  describe "a record class with no handler" do
    let(:widen) { records::WidenPath.new }

    it "is counted as unhandled and emits no elements" do
      handled = handlers.key?(widen.class)
      expect(handled).to be(false)

      recorder.record(widen.class, handled: handled, output: "")

      expect(recorder[records::WidenPath].to_h)
        .to eq(seen: 1, handled: 0, unhandled: 1, elements: {})
    end
  end

  describe "#record" do
    it "keeps record classes apart, in first-seen order" do
      recorder.record(records::SetMapMode, handled: true, output: "")
      recorder.record(records::ExtTextOutW, handled: true, output: "<text>a</text>")
      recorder.record(records::SetMapMode, handled: true, output: "")

      expect(recorder.wire_classes).to eq([records::SetMapMode, records::ExtTextOutW])
      expect(recorder[records::SetMapMode].seen).to eq(2)
      expect(recorder[records::SetMapMode].elements).to be_empty
    end

    it "returns nil for a class it never saw" do
      expect(recorder[records::Polygon16]).to be_nil
    end

    it "scans only opening tags, including prefixed names" do
      output = "<g transform=\"x\">\n<path d=\"M 1 1\" /></g>\n<svg:text>a</svg:text>"
      recorder.record(records::Polygon16, handled: true, output: output)

      expect(recorder[records::Polygon16].elements).to eq("g" => 1, "path" => 1, "svg:text" => 1)
    end

    it "does not count '<' inside CDATA text or comments as an element" do
      output = "<text x=\"1\"><![CDATA[a<b x<path ]]>]]></text>\n<!-- <g> --><tspan>c</tspan>"
      recorder.record(records::ExtTextOutW, handled: true, output: output)

      expect(recorder[records::ExtTextOutW].elements).to eq("text" => 1, "tspan" => 1)
    end

    it "accepts a Struct stand-in class and names it by its last constant segment" do
      stand_in = Struct.new(:i_type)
      stub_const("Example::Records::FakeRecord", stand_in)
      recorder.record(stand_in, handled: false)

      expect(recorder.to_h).to eq("FakeRecord" => { seen: 1, handled: 0, unhandled: 1, elements: {} })
    end
  end
end
