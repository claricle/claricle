# frozen_string_literal: true

require "spec_helper"
require "yaml"
require "claricle/emfsvg/visitors"

RSpec.describe "EMF to SVG lossiness ledger" do
  let(:path) { File.expand_path("../../../../data/ledger/emf_to_svg.yml", __dir__) }
  let(:ledger) { YAML.safe_load_file(path) }
  let(:records) { Eikogram::Emf::Emr::Binary::Records }
  let(:handlers) { Claricle::Emfsvg::Visitors::EmrVisitor::HANDLERS }
  let(:wire_classes) { records.constants(false).map { |name| records.const_get(name, false) }.grep(Class).uniq }
  let(:points) { [{ x: 2, y: 3 }, { x: 15, y: 3 }, { x: 15, y: 12 }, { x: 2, y: 12 }] }
  let(:box) { { left: 0, top: 0, right: 20, bottom: 20 } }
  let(:bitmap_header) { [40, 1, 1, 1, 24, 0, 4, 0, 0, 0, 0].pack("V3v2V6") }
  let(:bitmap_pixels) { [0, 0, 255, 0].pack("C4") }
  let(:drawing_inputs) do
    inputs = {}
    %w[Polygon Polyline PolylineTo PolyBezier PolyBezierTo PolyPolygon PolyPolyline PolyDraw].each do |family|
      inputs[family] = point_fields(family, :aptl, :cptl, :c_ptl_total)
      inputs["#{family}16"] = point_fields(family, :apts, :cpts, :c_pts_total)
    end
    %w[Arc ArcTo Chord Pie].each do |name|
      inputs[name] = { rcl_box: box, ptl_start: points[0], ptl_end: points[1] }
    end
    inputs.merge(
      bitmap_inputs,
      "MoveToEx" => { origin: points[2] },
      "ExtSelectClipRgn" => { dw_mode: 1, cb_rgn_data: 32, rgn_data: { bounds: box } }
    )
  end

  def point_fields(family, array, count, total)
    case family
    when "PolyPolygon", "PolyPolyline"
      { array => points, total => points.length, n_polys: 1, a_poly_counts: [points.length] }
    when "PolyDraw"
      { array => points, count => points.length, ab_types: [1, 2, 2, 2] }
    when "PolylineTo", "PolyBezierTo"
      { array => points.drop(1), count => points.length - 1 }
    else
      { array => points, count => points.length }
    end
  end

  def bitmap_inputs
    dib = bitmap_header + bitmap_pixels
    {
      "StretchDIBits" => bitmap_offsets(80).merge(trailing: dib, cx_dest: 1, cy_dest: 1),
      "StretchBlt" => bitmap_offsets(108).merge(body: dib, cx_dest: 1, cy_dest: 1),
      "AlphaBlend" => { body: dib, rcl_bounds: box },
      "TransparentBlt" => { body: dib, rcl_bounds: box },
      "CreateMonoBrush" => pattern_bitmap(dib),
      "CreateDibPatternBrushPt" => pattern_bitmap(dib)
    }
  end

  def bitmap_offsets(offset)
    { off_bmi_src: offset, cb_bmi_src: bitmap_header.bytesize,
      off_bits_src: offset + bitmap_header.bytesize, cb_bits_src: bitmap_pixels.bytesize }
  end

  def pattern_bitmap(dib)
    { off_bmi: 32, cb_bmi: bitmap_header.bytesize,
      off_bits: 32 + bitmap_header.bytesize, cb_bits: bitmap_pixels.bytesize, body: dib }
  end

  def dispatch(visitor, name, **fields)
    wire = records.const_get(name, false).new(**fields)
    Eikogram::Emf::Model::Emr::Records::WireAdapter.new(wire: wire).accept(visitor)
  end

  def emitted_bytes(name)
    builder = Claricle::Emfsvg::SvgBuilder.new
    visitor = Claricle::Emfsvg::Visitors::EmrVisitor.new(
      builder, Claricle::Emfsvg::DeviceContext.new, Claricle::Emfsvg::ObjectTable.new,
      Claricle::Emfsvg::TransformStack.new, nil, false, Claricle::Emfsvg::Options.new
    )
    case name
    when "MoveToEx"
      dispatch(visitor, "BeginPath")
    when "CloseFigure", "FillPath", "StrokePath", "StrokeAndFillPath", "SelectClipPath"
      dispatch(visitor, "BeginPath")
      dispatch(visitor, "MoveToEx", origin: points[0])
      dispatch(visitor, "LineTo", origin: points[1])
      dispatch(visitor, "EndPath") if name == "SelectClipPath"
    when "OffsetClipRgn"
      dispatch(visitor, "IntersectClipRect", rcl_clip: box)
    end

    before = builder.to_s.bytesize
    dispatch(visitor, name, **drawing_inputs.fetch(name, {}))
    builder.to_s.bytesize - before
  end

  it "lists every wire class and handler exactly once" do
    keys = Psych.parse_file(path).root.children.each_slice(2).map { |key, _entry| key.value }
    expected = (wire_classes | handlers.keys).map { |klass| klass.name.delete_prefix("#{records}::") }

    expect(expected).to all(match(/\A\w+\z/))
    expect(keys).to match_array(expected)
  end

  it "records a target, disposition and reason for each class" do
    aggregate_failures do
      ledger.each do |name, entry|
        expect(entry).to match(
          "target" => match(/\S/),
          "status" => match(/\A(?:lossless|approximated|dropped)\z/),
          "note" => match(/\S/)
        ), "Invalid ledger entry for #{name}: #{entry.inspect}"
      end
    end
  end

  it "marks every unhandled wire class as dropped" do
    aggregate_failures do
      (wire_classes - handlers.keys).each do |klass|
        name = klass.name.delete_prefix("#{records}::")
        expect(ledger.fetch(name)).to include("status" => "dropped"), "#{name} has no visitor handler"
      end
    end
  end

  it "exercises drawing paths that would otherwise get empty or degenerate inputs" do
    stateful = %w[CloseFigure FillPath StrokePath StrokeAndFillPath OffsetClipRgn SelectClipPath]
    aggregate_failures do
      (drawing_inputs.keys + stateful).each do |name|
        expect(emitted_bytes(name)).to be_positive, "#{name} fixture did not exercise drawing"
      end
    end
  end

  it "emits nothing for registered handlers ledgered as dropped" do
    aggregate_failures do
      handlers.each_key do |klass|
        name = klass.name.delete_prefix("#{records}::")
        next unless ledger.fetch(name).fetch("status") == "dropped"

        expect(emitted_bytes(name)).to eq(0), "#{name} emitted SVG despite being ledgered as dropped"
      end
    end
  end
end
