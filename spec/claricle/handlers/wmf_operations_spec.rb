# frozen_string_literal: true

require "json"
require "tmpdir"

# WMF in Claricle: detection, inspection through eikogram-emf's WMF parser,
# the no-conformance boundary, and the native hub conversion lane (WMF is a
# source-only hub format).
RSpec.describe "Claricle WMF operations" do
  registry = Claricle.const_get(:Registry)
  wmf_class = Claricle.const_get(:Handlers).const_get(:Wmf)
  hub_conversion = Claricle.const_get(:HubConversion)

  inspect_fixtures = File.expand_path("../../fixtures/inspect", __dir__)
  detector_fixtures = File.expand_path("../../fixtures/detector", __dir__)

  placeable_bytes = File.binread(File.join(inspect_fixtures, "placeable.wmf"))
  standard_bytes = File.binread(File.join(inspect_fixtures, "standard.wmf"))
  missing_eof_bytes = File.binread(File.join(inspect_fixtures, "missing_eof.wmf"))
  truncated_bytes = File.binread(File.join(inspect_fixtures, "truncated.wmf"))
  emf_bytes = File.binread(File.join(inspect_fixtures, "valid.emf"))

  def inspect_content(bytes)
    Claricle::Image.from_content(bytes, format: :wmf).inspection
  end

  describe "detection" do
    it "detects placeable and standard WMF from content and from a path" do
      [placeable_bytes, standard_bytes].each do |bytes|
        expect(Claricle.detect(bytes)).to eq(:wmf)

        Dir.mktmpdir do |dir|
          path = File.join(dir, "drawing.wmf")
          File.binwrite(path, bytes)
          expect(Claricle::Image.from_path(path).format).to eq(:wmf)
        end
      end
    end

    it "recognises the same headers through the handler's own probe" do
      expect(wmf_class.detect_format(placeable_bytes)).to eq(:wmf)
      expect(wmf_class.detect_format(standard_bytes)).to eq(:wmf)
    end

    it "declines EMF bytes" do
      expect(wmf_class.detect_format(emf_bytes)).to be_nil
      expect(Claricle.detect(emf_bytes)).to eq(:emf)
    end

    it "requires a complete standard header and declines short input" do
      expect(wmf_class.detect_format("\x01\x00\x09\x00".b)).to be_nil
      expect(wmf_class.detect_format("\xD7\xCD\xC6".b)).to be_nil
      expect(wmf_class.detect_format(standard_bytes.byteslice(0, 18))).to eq(:wmf)
    end
  end

  describe "inspection" do
    it "reports placeable bounds, header properties and the record inventory" do
      inspection = inspect_content(placeable_bytes)

      expect(inspection).to have_attributes(
        format: "wmf", width: 100.0, height: 50.0, dpi: nil,
        color_space: nil, parse_status: "ok", issues: []
      )
      expect(inspection.meta).to eq(
        "variant" => "placeable",
        "type" => 1,
        "type_name" => "memory",
        "version" => "0x0300",
        "windows_version" => "3.0",
        "header_size_words" => 9,
        "size_words" => 29,
        "number_of_objects" => 0,
        "max_record_words" => 7,
        "number_of_members" => 0,
        "record_count" => 4,
        "record_types" => {
          "META_EOF" => 1, "META_LINETO" => 1, "META_MOVETO" => 1, "META_RECTANGLE" => 1
        },
        "error_count" => 0,
        "placeable" => {
          "left" => 10, "top" => 20, "right" => 110, "bottom" => 70,
          "inch" => 1440, "handle" => 0, "checksum" => 21_127
        }
      )
    end

    it "reports a standard metafile's type, Windows version and records without dimensions" do
      inspection = inspect_content(standard_bytes)

      expect(inspection).to have_attributes(
        format: "wmf", width: nil, height: nil, parse_status: "ok", issues: []
      )
      expect(inspection.meta).to eq(
        "variant" => "standard",
        "type" => 2,
        "type_name" => "disk",
        "version" => "0x0100",
        "windows_version" => "1.0",
        "header_size_words" => 9,
        "size_words" => 22,
        "number_of_objects" => 0,
        "max_record_words" => 5,
        "number_of_members" => 0,
        "record_count" => 3,
        "record_types" => {
          "META_EOF" => 1, "META_SETWINDOWEXT" => 1, "META_SETWINDOWORG" => 1
        },
        "error_count" => 0
      )
      expect(inspection.meta).not_to have_key("placeable")
    end

    it "inspects a path-born metafile and renders every value as JSON" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "drawing.wmf")
        File.binwrite(path, placeable_bytes)
        inspection = Claricle::Image.from_path(path).inspection

        expect(inspection.format).to eq("wmf")
        expect(inspection.width).to eq(100.0)
        expect(JSON.parse(inspection.to_json)["meta"]).to eq(inspection.meta)
      end
    end

    it "reports a recovered placeable checksum mismatch in error_count" do
      bytes = placeable_bytes.dup
      bytes[20, 2] = [0].pack("v")

      inspection = inspect_content(bytes)

      expect(inspection.parse_status).to eq("ok")
      expect(inspection.meta).to include("error_count" => 1)
      expect(inspection.meta.dig("placeable", "checksum")).to eq(0)
    end

    it "reports a missing EOF record as a failed parse with its offset" do
      inspection = inspect_content(missing_eof_bytes)

      expect(inspection).to have_attributes(
        format: "wmf", width: nil, height: nil, meta: nil, parse_status: "failed"
      )
      expect(inspection.issues.map { |issue| [issue.severity, issue.code, issue.location&.byte_offset] })
        .to eq([["error", "wmf.parse_error", 38]])
      expect(inspection.issues.first.message).to include("missing EOF record")
    end

    it "reports a truncated standard header as a failed parse without a location" do
      inspection = inspect_content(truncated_bytes)

      expect(inspection).to have_attributes(format: "wmf", meta: nil, parse_status: "failed")
      expect(inspection.issues.map { |issue| [issue.severity, issue.code, issue.location] })
        .to eq([["error", "wmf.parse_error", nil]])
      expect(inspection.issues.first.message).to include("truncated WMF standard header")
    end

    it "reports the detector-only header fixtures as failed rather than raising" do
      %w[std.wmf place.wmf].each do |name|
        bytes = File.binread(File.join(detector_fixtures, name))

        expect(Claricle.detect(bytes)).to eq(:wmf)
        expect(inspect_content(bytes).parse_status).to eq("failed")
      end
    end
  end

  describe "conformance boundary" do
    it "raises UnsupportedFormat for conform, matching the hub's lack of a WMF lens" do
      expect { Claricle::Image.from_content(placeable_bytes).conformance_report }
        .to raise_error(Claricle::UnsupportedFormat, "format :wmf is not supported for conform")
    end
  end

  describe "capabilities" do
    it "reports inspect, and convert only through the native hub lane" do
      expect(registry.capabilities_for(:wmf))
        .to eq(Claricle::Native.available? ? %i[inspect convert] : %i[inspect])
      expect(registry.profiles_for(:wmf)).to eq([])
      expect(Claricle.formats).to include(:wmf)
    end
  end

  describe "conversion" do
    wmf_targets = -> { hub_conversion.targets_for(:wmf) }

    it "advertises the WMF targets the native matrix carries" do
      expect(registry.convert_targets_for(:wmf)).to eq(wmf_targets.call)
      expect(hub_conversion.applicable?(:wmf, :svg)).to eq(wmf_targets.call.include?(:svg))
    end

    it "converts or loudly refuses WMF for every target the native matrix carries" do
      targets = wmf_targets.call
      if targets.empty?
        skip "claricle-ffi hub library has no WMF source (installed eikogram-svg predates " \
             "claricle 0.4.5); rebuild the native library to run WMF conversion"
      end

      targets.each do |to|
        conversion = Claricle::Image.from_content(placeable_bytes, format: :wmf).convert(to: to)

        expect(conversion).to have_attributes(source_format: "wmf", target_format: to.to_s)
        expect(conversion.content).not_to be_empty
      rescue Claricle::ProjectionError => e
        # The placeable frame and pen carry state CGM/PS cannot represent
        # and the bitmap has no QR modules; the hub refuses loudly with
        # the loss list rather than dropping them silently.
        expect(e.loss).to be_an(Array).and(be_any)
      end
    end

    it "raises UnsupportedFormat when the native matrix has no WMF lane" do
      skip "the native hub carries a WMF source" unless wmf_targets.call.empty?

      expect { Claricle::Image.from_content(placeable_bytes, format: :wmf).convert(to: :svg) }
        .to raise_error(Claricle::UnsupportedFormat, "format :wmf is not supported for convert to :svg")
    end

    it "raises UnsupportedFormat from the handler's own convert without a WMF lane" do
      skip "the native hub carries a WMF source" unless wmf_targets.call.empty?

      image = Claricle::Image.from_content(placeable_bytes, format: :wmf)
      expect { wmf_class.new.convert(image, to: :svg) }
        .to raise_error(Claricle::UnsupportedFormat, "format :wmf is not supported for convert to :svg")
    end
  end
end
