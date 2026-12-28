# frozen_string_literal: true

require "eikogram-pdf"
require_relative "../support/cgm_builder"

# Every example renders a real binary metafile -- a committed fixture from
# spec/fixtures/cgm (see its README.adoc) or one built here with CgmBuilder --
# and reads the PDF back with eikogram-pdf. No doubles.
RSpec.describe Claricle::Cgmpdf do
  fixtures = File.expand_path("../fixtures/cgm", __dir__)
  builder = CgmBuilder

  def render(octets) = described_class.to_pdf(octets)

  def fixture(name) = File.binread(File.join(File.expand_path("../fixtures/cgm", __dir__), name))

  def page_of(pdf) = Eikogram::Pdf.parse(pdf).pages.first

  # Every content-stream operator as [keyword, operands].
  def operators(pdf)
    Eikogram::Pdf::Content::Parser.parse(page_of(pdf).decoded_content)
                                  .each_invocation.map { |operator, operands| [operator.name, operands] }
  end

  def keywords(pdf) = operators(pdf).map(&:first)

  def operands_of(pdf, keyword) = operators(pdf).select { |name, _| name == keyword }.map(&:last)

  shared_examples "a valid one-page PDF" do |name, size|
    let(:pdf) { render(fixture(name)).pdf }

    it "has one page whose size is the VDC extent" do
      document = Eikogram::Pdf.parse(pdf)
      expect(document.pages.count).to eq(1)
      expect(document.pages.first.media_box).to eq([0, 0, *size])
    end

    it "passes Lens" do
      report = Eikogram::Pdf::Lens.validate(pdf)
      expect(report.valid).to be(true), report.diagnostics.map(&:message).join("; ")
    end

    it "is byte-identical across two renders" do
      expect(render(fixture(name)).pdf).to eq(pdf)
    end
  end

  describe "lines.cgm" do
    include_examples "a valid one-page PDF", "lines.cgm", [200, 100]

    let(:pdf) { render(fixture("lines.cgm")).pdf }

    it "strokes each polyline in its indexed colour and width" do
      expect(operands_of(pdf, "RG")).to eq([[1, 0, 0], [0, 0, 0]])
      expect(operands_of(pdf, "w")).to eq([[2], [1]])
      expect(keywords(pdf).count("S")).to eq(2)
      expect(operands_of(pdf, "l")).to eq([[190, 10], [190, 90], [100, 50]])
    end

    it "fills nothing and warns about nothing" do
      expect(keywords(pdf) & %w[f f* B B*]).to be_empty
      expect(render(fixture("lines.cgm")).warnings).to be_empty
    end
  end

  describe "polygons.cgm" do
    include_examples "a valid one-page PDF", "polygons.cgm", [300, 150]

    let(:pdf) { render(fixture("polygons.cgm")).pdf }

    it "fills the solid areas with their direct colours, even-odd" do
      expect(operands_of(pdf, "rg")).to eq([[0, 0, 1], [1, 1, 0]])
      expect(keywords(pdf).count("f*")).to eq(2)
    end

    it "strokes the visible edge and the hollow polygon set" do
      expect(operands_of(pdf, "RG")).to eq([[0, 1, 0], [1, 0, 0]])
      expect(operands_of(pdf, "w")).to eq([[3], [1]])
      expect(keywords(pdf).count("S")).to eq(2)
    end

    it "draws the polygon set as two closed squares" do
      moves = operands_of(pdf, "m")
      expect(moves).to include([170, 30], [210, 30])
      expect(keywords(pdf).count("h")).to eq(5)
    end
  end

  describe "circles.cgm" do
    include_examples "a valid one-page PDF", "circles.cgm", [400, 200]

    let(:pdf) { render(fixture("circles.cgm")).pdf }

    it "draws each circle as four Bézier quarters" do
      expect(keywords(pdf).count("c")).to eq(8)
      expect(operands_of(pdf, "m")).to eq([[180, 100], [350, 100]])
    end

    it "fills the solid circle in its table colour and only strokes the empty one" do
      expect(operands_of(pdf, "rg")).to eq([[0, 1, 0]])
      expect(keywords(pdf).count("f*")).to eq(1)
      expect(operands_of(pdf, "RG")).to eq([[0, 0, 0]])
      expect(keywords(pdf).count("S")).to eq(1)
    end
  end

  describe "text.cgm" do
    include_examples "a valid one-page PDF", "text.cgm", [200, 100]

    it "centres both strings in red and reduces the restricted label to fit its width" do
      result = render(fixture("text.cgm"))
      expect(result.warnings).to be_empty
      expect(operands_of(result.pdf, "Tj")).to eq([["Label"], ["Small"]])
      # Courier Bold has a cap height of 562 and an advance of 600 per
      # 1000 units. The first label is 20 units tall, the second 30 wide.
      expect(operands_of(result.pdf, "Tf")).to eq([[:F1, 35.5872], [:F1, 10]])
      expect(operands_of(result.pdf, "Tm")).to eq([[1, 0, 0, 1, 46.6192, 70], [1, 0, 0, 1, 85, 20]])
      expect(operands_of(result.pdf, "rg")).to eq([[1, 0, 0], [1, 0, 0]])
      page = page_of(result.pdf)
      expect(page.document.object(page.resources[:Font][:F1]).value[:BaseFont]).to eq(:"Courier-Bold")
    end
  end

  describe "arcs.cgm" do
    include_examples "a valid one-page PDF", "arcs.cgm", [400, 300]

    let(:result) { render(fixture("arcs.cgm")) }

    it "draws the ellipse, the arcs and the closed arcs" do
      expect(operands_of(result.pdf, "m")).to include([140, 240], [160, 200], [360, 220], [130, 120])
      expect(keywords(result.pdf).count("f*")).to eq(4)
      expect(operands_of(result.pdf, "m")).not_to include([300, 60])
    end

    it "closes the pie through its centre" do
      ops = operators(result.pdf)
      pie = ops.index(["m", [130, 120]])
      expect(ops[pie + 2]).to eq(["l", [80, 120]])
    end

    it "draws the label with a font fallback and reports all three warnings in stream order" do
      expect(operands_of(result.pdf, "Tj")).to eq([["label"]])
      expect(result.warnings.first.message).to include("Helvetica")
      expect(result.warnings).to all(be_a(Claricle::Cgmpdf::Warning))
      expect(result.warnings.map { |warning| [warning.code, warning.element] }).to eq(
        [[:unsupported_attribute, "TEXT"], [:unsupported_attribute, "RECTANGLE"],
         [:skipped_picture, "BEGIN PICTURE"]]
      )
      expect(result.warnings.map(&:offset)).to eq(result.warnings.map(&:offset).sort)
    end
  end

  describe "metafiles built in the spec" do
    {
      "Y" => [[[0, 1000], [2000, 0]], [1, 0, 0, -1, 0, 1000]],
      "X" => [[[2000, 0], [0, 1000]], [-1, 0, 0, 1, 2000, 0]],
      "X and Y" => [[[2000, 1000], [0, 0]], [-1, 0, 0, -1, 2000, 1000]]
    }.each do |axes, (extent, page_matrix)|
      it "keeps text and restricted text upright and aligned when #{axes} runs backwards" do
        octets = builder.metafile("labels", extent: extent) do |cgm|
          cgm.element(5, 15, builder.int(100))
          cgm.element(5, 18, builder.enum(3) + builder.enum(3) + builder.real(0) + builder.real(0))
          cgm.element(4, 4, builder.points([500, 300]) + builder.enum(1) + builder.string("A"))
          cgm.element(4, 5, builder.points([100, 50], [800, 600]) + builder.enum(1) + builder.string("A"))
        end
        pdf = render(octets).pdf

        # Reflect around each right/half anchor. The two reflections cancel
        # for glyphs, leaving the alignment offsets in reading coordinates.
        axes_matrix = page_matrix.first(4)
        expect(operands_of(pdf, "cm")).to eq([page_matrix, [*axes_matrix, 500, 300], [*axes_matrix, 800, 600]])
        expect(operands_of(pdf, "Tm")).to eq([[1, 0, 0, 1, -92.8969, -50], [1, 0, 0, 1, -46.4485, -25]])
        expect(keywords(pdf).grep(/\A[qQ]\z/)).to eq(%w[q Q q Q])
      end
    end

    it "uses Helvetica for an unknown font and aligns its right cap corner at the given point" do
      octets = builder.new.element(0, 1, builder.string("font")).element(1, 1, builder.int(1))
                      .element(1, 13, builder.string("Unknown")).picture("p", extent: [[0, 0], [200, 100]]) do |cgm|
        cgm.element(5, 15, builder.int(10))
        cgm.element(5, 18, builder.enum(3) + builder.enum(2) + builder.real(0) + builder.real(0))
        cgm.element(4, 4, builder.points([50, 50]) + builder.enum(1) + builder.string("A"))
      end.element(0, 2).bytes
      result = render(octets)

      # Helvetica's cap height is 718 and its A advances 667 units per em.
      expect(operands_of(result.pdf, "Tf")).to eq([[:F1, 13.9276]])
      expect(operands_of(result.pdf, "Tm")).to eq([[1, 0, 0, 1, 40.7103, 40]])
      expect(result.warnings.map(&:code)).to eq([:unsupported_attribute])
      expect(result.warnings.first.message).to include("Helvetica")
      page = page_of(result.pdf)
      expect(page.document.object(page.resources[:Font][:F1]).value[:BaseFont]).to eq(:Helvetica)
    end

    it "limits the cap height of restricted text before aligning its cap line" do
      octets = builder.metafile("cap", extent: [[0, 0], [200, 100]]) do |cgm|
        cgm.element(5, 15, builder.int(20))
        cgm.element(5, 18, builder.enum(1) + builder.enum(2) + builder.real(0) + builder.real(0))
        cgm.element(4, 5, builder.points([100, 10], [30, 70]) + builder.enum(1) + builder.string("A"))
      end
      pdf = render(octets).pdf

      expect(operands_of(pdf, "Tf")).to eq([[:F1, 13.9276]])
      expect(operands_of(pdf, "Tm")).to eq([[1, 0, 0, 1, 30, 60]])
    end

    { pattern: 2, hatch: 3 }.each do |style, code|
      it "skips a #{style} interior but keeps the underlying line and visible edge" do
        octets = builder.metafile(style.to_s, extent: [[0, 0], [100, 100]]) do |cgm|
          cgm.element(4, 1, builder.points([0, 0], [100, 100]))
          cgm.element(5, 22, builder.enum(code))
          cgm.element(5, 30, builder.enum(1))
          cgm.element(4, 11, builder.points([10, 10], [90, 90]))
        end
        result = render(octets)

        expect(keywords(result.pdf) & %w[f f* B B*]).to be_empty
        expect(operands_of(result.pdf, "m")).to eq([[0, 0], [10, 10]])
        expect(keywords(result.pdf).count("S")).to eq(2)
        expect(result.warnings.map(&:code)).to eq([:unsupported_attribute])
        expect(result.warnings.first.message).to include(style.to_s, "skipped")
      end
    end

    it "strokes CIRCULAR ARC CENTRE REVERSED clockwise across the angle wrap" do
      octets = builder.new.element(0, 1, builder.string("reversed")).element(1, 1, builder.int(2))
                      .picture("p", extent: [[0, 0], [100, 100]]) do |cgm|
        cgm.element(4, 20, builder.points([50, 50], [1, 0], [0, 1]) + builder.int(40))
      end.element(0, 2).bytes
      result = render(octets)

      expect(result.warnings).to be_empty
      expect(operands_of(result.pdf, "m")).to eq([[90, 50]])
      curves = operands_of(result.pdf, "c")
      expect(curves.map { |curve| curve.last(2) }).to eq([[50, 10], [10, 50], [50, 90]])
      expect(curves.first[1]).to be < 50
      expect(keywords(result.pdf).last).to eq("S")
    end

    [0.00006, 0.00004, 2e-9].each do |side|
      context "when a real VDC square of side #{side} is enlarged to fit the page" do
        let(:pdf) do
          extent = [0, side, side, 0].pack("g4")
          line = [0, side, side / 2, side / 2, side, 0].pack("g6")
          octets = builder.new.element(0, 1, builder.string("small")).element(1, 1, builder.int(1))
                          .element(1, 3, builder.enum(1)).element(0, 3, builder.string("p"))
                          .element(3, 2, [1, 8, 23].pack("n3")).element(2, 6, extent)
                          .element(0, 4).element(4, 1, line).element(0, 5).element(0, 2).bytes
          render(octets).pdf
        end

        it "maps both corners and the midpoint to their positions on the page" do
          expect(page_of(pdf).media_box).to eq([0, 0, 3, 3])
          sx, _, _, sy, tx, ty = operands_of(pdf, "cm").first
          points = operands_of(pdf, "m") + operands_of(pdf, "l")
          mapped = points.map { |x, y| [((sx * x) + tx).round(4), ((sy * y) + ty).round(4)] }

          expect(mapped).to eq([[0, 0], [1.5, 1.5], [3, 3]])
        end

        it "keeps the nominal stroke one point wide" do
          scale = operands_of(pdf, "cm").first.first
          expect(operands_of(pdf, "w").first.first * scale).to be_within(0.0001).of(1)
        end
      end
    end

    it "turns a downward-running VDC extent the right way up" do
      octets = builder.metafile("flipped", extent: [[0, 100], [200, 0]]) do |cgm|
        cgm.element(4, 1, builder.points([0, 100], [200, 0]))
      end
      pdf = render(octets).pdf

      expect(page_of(pdf).media_box).to eq([0, 0, 200, 100])
      expect(operands_of(pdf, "cm")).to eq([[1, 0, 0, -1, 0, 100]])
    end

    it "sizes a metric picture in millimetres" do
      metric = ->(cgm) { cgm.element(2, 1, builder.enum(1) + builder.real(1)) }
      octets = builder.metafile("metric", extent: [[0, 0], [254, 127]], descriptor: metric)

      expect(page_of(render(octets).pdf).media_box).to eq([0, 0, 720, 360])
    end

    it "scales both axes together to reach the minimum PDF page size" do
      pdf = render(builder.metafile("small", extent: [[0, 0], [2, 1]])).pdf

      expect(page_of(pdf).media_box).to eq([0, 0, 6, 3])
      expect(operands_of(pdf, "cm")).to eq([[3, 0, 0, 3, 0, 0]])
    end

    it "refuses a real VDC extent that would overflow the PDF matrix scale" do
      diagonal = [0, 0, 1e-30, 1e-30].pack("g4")
      octets = CgmBuilder.new.element(0, 1, builder.string("tiny")).element(1, 1, builder.int(1))
                         .element(1, 3, builder.enum(1)).element(0, 3, builder.string("p"))
                         .element(3, 2, [1, 8, 23].pack("n3")).element(2, 6, diagonal)
                         .element(0, 4).element(4, 1, diagonal).element(0, 5).element(0, 2).bytes

      expect { render(octets) }.to raise_error(Claricle::Cgmpdf::Error, /VDC extent/)
    end

    it "refuses an aspect ratio that cannot fit both PDF page limits" do
      octets = builder.metafile("narrow", extent: [[0, 0], [1, 30_000]])

      expect { render(octets) }.to raise_error(Claricle::Cgmpdf::Error, /VDC extent/)
    end

    # The diagonal of the VDC extent must end on the page's upper-right
    # corner, however many decimals the scale needs.
    {
      "a small metric factor" => [30_000, ->(cgm) { cgm.element(2, 1, builder.enum(1) + builder.real(0.001)) }],
      "the largest 16-bit extent" => [32_767, nil]
    }.each do |label, (side, descriptor)|
      it "maps the VDC extent exactly onto the page with #{label}" do
        octets = builder.metafile("fit", extent: [[0, 0], [side, side]], descriptor: descriptor) do |cgm|
          cgm.element(4, 1, builder.points([0, 0], [side, side]))
        end
        pdf = render(octets).pdf
        width = page_of(pdf).media_box[2]
        scale = operands_of(pdf, "cm").first.first

        expect(side * scale).to be_within(0.001).of(width)
      end
    end

    it "paints the background colour under the picture" do
      background = ->(cgm) { cgm.element(2, 7, builder.direct_colour(0, 0, 255)) }
      octets = builder.metafile("background", extent: [[0, 0], [50, 50]], descriptor: background)
      pdf = render(octets).pdf

      expect(operators(pdf).first(3)).to eq([["rg", [0, 0, 1]], ["re", [0, 0, 50, 50]], ["f", []]])
    end

    # ISO/IEC 8632-3 numbers class 1 as 8 COLOUR INDEX PRECISION, 9 MAXIMUM
    # COLOUR INDEX, 10 COLOUR VALUE EXTENT.
    it "uses 16-bit colour indices for the table, line, fill and edge" do
      colours = [255, 0, 0, 0, 255, 0, 0, 0, 255].pack("C*")
      octets = CgmBuilder.new.element(0, 1, builder.string("indexed")).element(1, 1, builder.int(1))
                         .element(1, 8, builder.int(16))
                         .picture("p", extent: [[0, 0], [10, 10]]) do |cgm|
        cgm.element(5, 34, [2].pack("n") + colours)
        cgm.element(5, 4, [2].pack("n"))
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
        cgm.element(5, 22, builder.enum(1))
        cgm.element(5, 23, [3].pack("n"))
        cgm.element(5, 30, builder.enum(1))
        cgm.element(5, 29, [4].pack("n"))
        cgm.element(4, 11, builder.points([1, 1], [5, 5]))
      end.element(0, 2).bytes
      result = render(octets)

      expect(operands_of(result.pdf, "RG")).to eq([[1, 0, 0], [0, 0, 1]])
      expect(operands_of(result.pdf, "rg")).to eq([[0, 1, 0]])
      expect(result.warnings).to be_empty
    end

    it "rejects a one-byte line colour when the metafile requires two" do
      octets = CgmBuilder.new.element(0, 1, builder.string("short")).element(1, 1, builder.int(1))
                         .element(1, 8, builder.int(16))
                         .picture("p", extent: [[0, 0], [10, 10]]) do |cgm|
        cgm.element(5, 4, builder.index_colour(0))
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
      end.element(0, 2).bytes
      result = render(octets)

      expect(result.warnings.map { |warning| [warning.code, warning.element] })
        .to eq([[:undecodable_element, "LINE COLOUR"]])
      expect(operands_of(result.pdf, "RG")).to eq([[0, 0, 0]])
    end

    it "reports an invalid COLOUR INDEX PRECISION and keeps the previous width" do
      octets = CgmBuilder.new.element(0, 1, builder.string("bad")).element(1, 1, builder.int(1))
                         .element(1, 8, builder.int(12))
                         .picture("p", extent: [[0, 0], [10, 10]]) do |cgm|
        cgm.element(5, 4, builder.index_colour(0))
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
      end.element(0, 2).bytes
      result = render(octets)

      expect(result.warnings.map { |warning| [warning.code, warning.element] })
        .to eq([[:undecodable_element, "COLOUR INDEX PRECISION"]])
      expect(operands_of(result.pdf, "RG")).to eq([[1, 1, 1]])
    end

    it "scales direct colour by the COLOUR VALUE EXTENT, after a MAXIMUM COLOUR INDEX" do
      octets = CgmBuilder.new.element(0, 1, builder.string("extent")).element(1, 1, builder.int(1))
                         .element(1, 9, builder.index_colour(255))
                         .element(1, 10, builder.direct_colour(0, 0, 0) + builder.direct_colour(100, 100, 100))
                         .picture("p", extent: [[0, 0], [10, 10]],
                                       descriptor: ->(cgm) { cgm.element(2, 2, builder.enum(1)) }) do |cgm|
        cgm.element(5, 4, builder.direct_colour(50, 100, 0))
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
      end.element(0, 2).bytes
      result = render(octets)

      expect(operands_of(result.pdf, "RG")).to eq([[0.5, 1, 0]])
      expect(result.warnings).to be_empty
    end

    it "reports METAFILE DEFAULTS REPLACEMENT, whose defaults are not applied" do
      line_width = [(5 << 12) | (3 << 5) | 4].pack("n") + builder.real(5)
      octets = CgmBuilder.new.element(0, 1, builder.string("defaults")).element(1, 1, builder.int(1))
                         .element(1, 12, line_width)
                         .picture("p", extent: [[0, 0], [10, 10]]) do |cgm|
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
      end.element(0, 2).bytes

      expect(render(octets).warnings.map { |warning| [warning.code, warning.element] })
        .to eq([[:unsupported_element, "METAFILE DEFAULTS REPLACEMENT"]])
    end

    it "draws a negative line width as zero and reports it" do
      octets = builder.metafile("negative", extent: [[0, 0], [100, 100]]) do |cgm|
        cgm.element(5, 3, builder.real(-3))
        cgm.element(4, 1, builder.points([0, 0], [100, 100]))
      end
      result = render(octets)

      expect(operands_of(result.pdf, "w")).to eq([[0]])
      expect(result.warnings.map { |warning| [warning.code, warning.element] })
        .to eq([[:malformed_metafile, "LINE WIDTH"]])
    end

    it "reports an element whose parameters do not decode and draws the rest" do
      octets = builder.metafile("short", extent: [[0, 0], [10, 10]]) do |cgm|
        cgm.element(4, 12, builder.points([5, 5]))
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
      end
      result = render(octets)

      expect(result.warnings.map(&:code)).to eq([:undecodable_element])
      expect(result.warnings.first.element).to eq("CIRCLE")
      expect(keywords(result.pdf).count("S")).to eq(1)
    end

    it "reports a truncated element stream as a malformed metafile" do
      octets = builder.metafile("cut", extent: [[0, 0], [10, 10]]) do |cgm|
        cgm.element(4, 1, builder.points([0, 0], [10, 10]))
      end
      result = render(octets.byteslice(0, octets.bytesize - 2))

      expect(result.warnings.map(&:code)).to eq([:malformed_metafile])
      expect(page_of(result.pdf).media_box).to eq([0, 0, 10, 10])
    end

    it "refuses a picture with no END PICTURE with a typed error" do
      octets = CgmBuilder.new.element(0, 1, builder.string("open")).element(1, 1, builder.int(1))
                         .element(0, 3, builder.string("p")).element(2, 6, builder.points([0, 0], [10, 10]))
                         .element(0, 4).element(4, 1, builder.points([0, 0], [10, 10])).bytes

      expect { render(octets) }.to raise_error(Claricle::Cgmpdf::Error, /could not be read/)
    end

    it "refuses a metafile cut inside its first picture with a typed error" do
      expect { render(fixture("polygons.cgm").byteslice(0, 60)) }
        .to raise_error(Claricle::Cgmpdf::Error, /could not be read/)
    end

    [0, -1].each do |factor|
      it "draws a metric picture with scale factor #{factor} in abstract scaling and warns" do
        metric = ->(cgm) { cgm.element(2, 1, builder.enum(1) + builder.real(factor)) }
        octets = builder.metafile("metric #{factor}", extent: [[0, 0], [100, 100]], descriptor: metric) do |cgm|
          cgm.element(4, 1, builder.points([0, 0], [100, 100]))
        end
        result = render(octets)

        expect(page_of(result.pdf).media_box).to eq([0, 0, 100, 100])
        expect(result.warnings.map { |warning| [warning.code, warning.element] })
          .to eq([[:malformed_metafile, "SCALING MODE"]])
        expect(keywords(result.pdf).count("S")).to eq(1)
      end
    end

    it "refuses a metafile with no picture with a ConversionError" do
      octets = CgmBuilder.new.element(0, 1, builder.string("empty")).element(1, 1, builder.int(1))
                         .element(0, 2).bytes

      expect { render(octets) }.to raise_error(Claricle::Cgmpdf::Error, /no picture/)
      expect(Claricle::Cgmpdf::Error.ancestors).to include(Claricle::ConversionError)
    end
  end

  it "has a committed fixture for every name the generator writes" do
    expect(Dir.children(fixtures).grep(/\.cgm\z/).sort).to eq(%w[arcs.cgm circles.cgm lines.cgm polygons.cgm text.cgm])
  end
end
