# frozen_string_literal: true

require "spec_helper"
require "claricle/emfsvg/visitors"

RSpec.describe "Converting with a Coverage::Recorder" do
  let(:records) { Eikogram::Emf::Emr::Binary::Records }
  let(:fixture) { File.expand_path("../../../fixtures/image1.emf", __dir__) }

  describe "image1.emf" do
    let(:recorder) { Claricle::Emfsvg::Coverage::Recorder.new }
    let!(:svg) { Claricle::Emfsvg.from_file(fixture, recorder: recorder) }

    it "leaves the SVG byte-identical to a conversion without one" do
      expect(svg).to eq(Claricle::Emfsvg.from_file(fixture))
    end

    it "counts the header once, as the record that opens <svg> and the translate <g>" do
      header = recorder[Eikogram::Emf::Model::Emr::Header]
      expect(header.to_h).to eq(seen: 1, handled: 1, unhandled: 0, elements: { "svg" => 1, "g" => 1 })
    end

    it "counts ExtTextOutW records as handled, each emitting a <text>" do
      text = recorder[records::ExtTextOutW]
      expect(text.handled).to be_positive
      expect([text.seen, text.unhandled]).to eq([text.handled, 0])
      expect(text.elements).to eq("text" => text.handled)
    end

    it "names the SVG elements other record classes emitted" do
      expect(recorder[records::Polygon16].elements.keys).to eq(["path"])
      expect(recorder[records::SetMapMode].handled).to be_positive
      expect(recorder[records::SetMapMode].elements).to be_empty
    end

    it "sees the header plus every record the renderer walks" do
      walked = Eikogram::Emf.parse(File.binread(fixture)).each.count
      expect(recorder.wire_classes.sum { |klass| recorder[klass].seen }).to eq(walked + 1)
    end
  end

  describe "a record with no handler" do
    let(:recorder) { Claricle::Emfsvg::Coverage::Recorder.new }
    let(:builder) { Claricle::Emfsvg::SvgBuilder.new }
    let(:visitor) do
      Claricle::Emfsvg::Visitors::EmrVisitor.new(
        builder, Claricle::Emfsvg::DeviceContext.new, Claricle::Emfsvg::ObjectTable.new,
        Claricle::Emfsvg::TransformStack.new, nil, false, Claricle::Emfsvg::Options.new(recorder: recorder)
      )
    end
    let(:synthetic) { Struct.new(:wire_class).new(records::WidenPath) }

    it "is counted as unhandled and emits no elements" do
      expect(Claricle::Emfsvg::Visitors::EmrVisitor::HANDLERS).not_to have_key(records::WidenPath)

      2.times { visitor.visit_emr_wire_record(synthetic) }

      expect(recorder[records::WidenPath].to_h).to eq(seen: 2, handled: 0, unhandled: 2, elements: {})
      expect(builder.out).to be_empty
    end
  end
end
