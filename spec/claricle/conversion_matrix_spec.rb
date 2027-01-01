# frozen_string_literal: true

require "tmpdir"

# The conversion matrix the gem advertises must be the matrix that actually
# converts: every bidirectional pair works with real fixture bytes in both
# directions, every advertised pair has a route, and the documented
# unsupported cells (same format, WMF as a target, and any pair the loaded
# hub matrix does not carry) raise with their documented message. Hub-only
# cells document the upstream projection refusals rather than hiding them.
RSpec.describe "Claricle bidirectional conversion matrix" do
  registry = Claricle.const_get(:Registry)
  hub_conversion = Claricle.const_get(:HubConversion)
  hub = Claricle::Native.available?
  native_matrix = Claricle::Native.matrix
  codec_formats = %i[jpeg webp tiff gif bmp avif jxl heic]

  fixtures = File.expand_path("../fixtures/convert", __dir__)
  codec_fixtures = File.expand_path("../fixtures/codecs", __dir__)
  read_fixture = ->(name) { File.binread(File.join(fixtures, name)) }

  fixture_bytes = {
    svg: read_fixture.call("rect_and_line.svg"),
    emf: read_fixture.call("rect_and_line.emf"),
    eps: read_fixture.call("rect_and_line.eps"),
    ps: read_fixture.call("rect_and_line.ps"),
    pdf: read_fixture.call("sample.pdf"),
    cgm: read_fixture.call("sample.cgm"),
    png: File.binread(File.expand_path("../fixtures/detector/valid.png", __dir__)),
    dib: read_fixture.call("one_pixel.dib"),
    qr: read_fixture.call("qr.png"),
    wmf: File.binread(File.expand_path("../fixtures/inspect/placeable.wmf", __dir__)),
    jpeg: File.binread(File.join(codec_fixtures, "one_pixel.jpg")),
    webp: File.binread(File.join(codec_fixtures, "one_pixel.webp")),
    tiff: File.binread(File.join(codec_fixtures, "one_pixel.tiff")),
    gif: File.binread(File.join(codec_fixtures, "one_pixel.gif")),
    bmp: File.binread(File.join(codec_fixtures, "one_pixel.bmp")),
    avif: File.binread(File.join(codec_fixtures, "one_pixel.avif")),
    jxl: File.binread(File.join(codec_fixtures, "one_pixel.jxl")),
    heic: File.binread(File.join(codec_fixtures, "one_pixel.heic"))
  }

  all_formats = (%i[cgm dib emf eps pdf png ps qr svg wmf] + codec_formats).sort
  let(:bytes) { fixture_bytes }
  rasters = %i[png dib] + codec_formats
  vectors = %i[svg emf eps ps cgm pdf]

  # The gem formats the loaded hub library's matrix carries. The hub's
  # single `ps` stands for the gem's :ps and :eps spellings. A library that
  # predates the raster codec lane carries no matrix row for those eight
  # formats, and one built before WMF carries no wmf row; a format absent
  # from the matrix advertises no convert targets.
  hub_carried = if native_matrix
                  native_matrix.keys.flat_map { |format| format == :ps ? %i[ps eps] : [format] }
                else
                  []
                end

  # Whether the loaded hub library's matrix advertises a pair. The matrix is
  # the authority for what the hub lane can be asked for; pairs outside it
  # raise UnsupportedFormat.
  hub_pair = ->(from, to) { hub_conversion.applicable?(from, to) }

  # The documented target set for each format in this environment. With the
  # native hub lane loaded, every format the library's matrix carries
  # converts to every other carried format, except that nothing targets WMF
  # (source-only) and same-format conversion is refused. A library that
  # predates a format (the raster codec lane, or WMF) carries no row for it,
  # so that format has no convert targets. Without the hub lane only the
  # Ruby handler declarations exist.
  ruby_matrix = {
    svg: %i[eps ps emf],
    emf: %i[svg eps ps],
    eps: %i[svg emf ps],
    ps: %i[svg emf eps],
    cgm: %i[pdf],
    pdf: [],
    png: [],
    dib: [],
    qr: [],
    wmf: []
  }.merge(codec_formats.to_h { |format| [format, []] })

  documented_matrix = all_formats.to_h do |format|
    targets =
      if !hub
        ruby_matrix.fetch(format)
      elsif hub_carried.include?(format)
        hub_carried - [:wmf, format]
      else
        []
      end
    [format, targets.sort]
  end

  # Exercises a real conversion and the contract every cell shares: the
  # reported formats, a reported lossiness level, a real loss report shape,
  # non-empty bytes that detect as the target (QR's canonical bytes are a
  # PNG rendering, documented by Handlers::Qr).
  def expect_conversion(from, content, to)
    result = Claricle::Image.from_content(content, format: from).convert(to: to)
    expect_conversion_metadata(from, to, result)
    expect_conversion_content(to, result.content)
    result
  end

  def expect_conversion_metadata(from, to, result)
    expect(result).to have_attributes(source_format: from.to_s, target_format: to.to_s)
    expect(Claricle::Models::Conversion::LOSSINESS_LEVELS).to include(result.lossiness)
    expect(result.loss).to be_nil.or be_an(Array)
  end

  def expect_conversion_content(to, content)
    expect(content).to be_a(String)
    expect(content).not_to be_empty
    detected = to == :qr ? :png : to
    expect(Claricle.detect(content)).to eq(detected),
                                        "output detected as #{detected.inspect}, expected #{to.inspect}"
  end

  # Some hub vector projections (svg/emf/eps/ps -> CGM) refuse content that
  # carries device-space or stroke details the CGM model cannot hold. A
  # projection of the committed PDF fixture lowers cleanly and is the real
  # source bytes used for those cells.
  def source_bytes_for(format)
    @source_bytes ||= {}
    @source_bytes[format] ||= if %i[svg emf eps ps].include?(format)
                                expect_conversion(:pdf, bytes.fetch(:pdf), format).content
                              else
                                bytes.fetch(format)
                              end
  end

  describe "the advertised matrix" do
    it "lists the formats available with or without the native hub" do
      expected = hub ? all_formats : %i[cgm emf eps pdf png ps svg wmf]
      expect(Claricle.formats).to eq(expected.sort)
    end

    it "advertises exactly the documented targets for every format" do
      all_formats.each do |format|
        targets = registry.convert_targets_for(format)
        expect(targets).to eq(targets.uniq), "#{format} advertises duplicate targets"
        expect(targets.sort).to eq(documented_matrix.fetch(format).sort), "#{format} convert_to drifted"
      end
    end

    it "never advertises same-format or a wmf target" do
      all_formats.each do |format|
        targets = registry.convert_targets_for(format)
        expect(targets).not_to include(format), "#{format} advertises itself"
        expect(targets).not_to include(:wmf), "#{format} advertises the source-only wmf target"
      end
    end

    it "advertises the complete seventeen-format matrix when the hub carries it" do
      missing = (codec_formats + [:wmf]) - hub_carried
      if missing.any?
        skip "installed claricle-ffi library predates the raster codec lane or WMF (missing " \
             "#{missing.join(", ")}); eikogram-svg 0.14.12+ / claricle-ffi 0.1.1+ supplies them"
      end

      # Every carried format converts to every other carried format, except
      # that nothing targets wmf (source-only) and never itself.
      all_formats.each do |format|
        expect(registry.convert_targets_for(format).sort)
          .to eq((all_formats - [:wmf, format]).sort)
      end
    end

    it "gives every advertised pair a handler, inbound or hub route" do
      formats = hub ? all_formats : %i[cgm emf eps pdf png ps svg wmf]
      formats.each do |from|
        registry.convert_targets_for(from).each do |to|
          routed =
            if registry.handler_for(from).convert_targets.include?(to)
              :handler
            elsif registry.inbound_handler(from: from, to: to)
              :inbound
            elsif hub_conversion.applicable?(from, to)
              :hub
            end
          expect(routed).not_to be_nil, "#{from} -> #{to} is advertised without a route"
        end
      end
    end

    it "advertises every pair a handler declares" do
      registry.const_get(:HANDLER_CLASSES).each do |klass|
        klass.supported_formats.each do |from|
          klass.convert_targets.each do |to|
            next if from == to

            message = "#{klass} declares #{from} -> #{to} but it is not advertised"
            expect(registry.convert_targets_for(from)).to include(to), message
          end
          klass.convert_sources.each do |source|
            next if source == from

            message = "#{klass} accepts #{source} but its target is not advertised"
            expect(registry.convert_targets_for(source)).to include(from), message
          end
        end
      end
    end

    it "advertises every native hub matrix pair, with the gem's eps spelling of ps" do
      skip "claricle-ffi hub library not loadable" unless hub

      gem_sources = { ps: %i[ps eps] }
      Claricle::Native.matrix.each do |hub_from, hub_targets|
        gem_sources.fetch(hub_from, [hub_from]).each do |from|
          hub_targets.each do |hub_target|
            (hub_target == :ps ? %i[ps eps] : [hub_target]).each do |to|
              next if to == from

              message = "hub #{hub_from} -> #{hub_target} is missing from #{from}"
              expect(registry.convert_targets_for(from)).to include(to), message
            end
          end
        end
      end
    end
  end

  describe "Ruby handler pairs convert both ways" do
    %i[svg emf eps ps].combination(2).each do |a, b|
      it "converts #{a} <-> #{b} with the detected output format" do
        expect_conversion(a, bytes.fetch(a), b)
        expect_conversion(b, bytes.fetch(b), a)
      end
    end
  end

  describe "native hub vector pairs convert both ways" do
    before { skip "claricle-ffi hub library not loadable" unless hub }

    hub_vectors = %i[svg emf eps ps pdf cgm]
    hub_vectors.combination(2).each do |a, b|
      it "converts #{a} <-> #{b} in both directions" do
        expect_conversion(a, source_bytes_for(a), b)
        expect_conversion(b, source_bytes_for(b), a)
      end
    end
  end

  describe "vector -> raster and png <-> dib" do
    before { skip "claricle-ffi hub library not loadable" unless hub }

    vectors.each do |from|
      it "rasterizes #{from} to PNG and DIB" do
        expect_conversion(from, bytes.fetch(from), :png)
        expect_conversion(from, bytes.fetch(from), :dib)
      end
    end

    it "converts PNG to DIB and back" do
      dib = expect_conversion(:png, bytes.fetch(:png), :dib)
      expect(dib.content.byteslice(0, 4).unpack1("V")).to eq(40)
      expect(dib.content).to eq(bytes.fetch(:dib))

      png = expect_conversion(:dib, bytes.fetch(:dib), :png)
      expect(Claricle::Image.from_content(png.content).format).to eq(:png)
    end
  end

  describe "raster codec formats through the native hub" do
    before { skip "claricle-ffi hub library not loadable" unless hub }

    codec_formats.each do |codec|
      it "decodes #{codec} to PNG and encodes PNG to #{codec}" do
        unless hub_carried.include?(codec)
          skip "installed claricle-ffi library predates the raster codec lane (missing #{codec}); " \
               "eikogram-svg 0.14.12+ / claricle-ffi 0.1.1+ supplies it"
        end

        expect_conversion(codec, bytes.fetch(codec), :png)
        expect_conversion(:png, bytes.fetch(:png), codec)
      end
    end

    it "converts between every pair of carried codec formats" do
      missing = codec_formats - hub_carried
      if missing.any?
        skip "installed claricle-ffi library predates the raster codec lane (missing " \
             "#{missing.join(", ")}); eikogram-svg 0.14.12+ / claricle-ffi 0.1.1+ supplies it"
      end

      codec_formats.combination(2).each do |a, b|
        expect_conversion(a, bytes.fetch(a), b)
        expect_conversion(b, bytes.fetch(b), a)
      end
    end

    it "advertises every target of each carried codec" do
      missing = codec_formats - hub_carried
      if missing.any?
        skip "installed claricle-ffi library predates the raster codec lane (missing " \
             "#{missing.join(", ")}); eikogram-svg 0.14.12+ / claricle-ffi 0.1.1+ supplies it"
      end

      codec_formats.each do |codec|
        targets = registry.convert_targets_for(codec)
        expect(targets).to include(:png, :dib, :qr, :svg, :emf, :cgm, :pdf, :ps, :eps)
        expect(targets).to include(*(codec_formats - [codec]))
        expect(targets).not_to include(:wmf, codec)
      end
    end
  end

  it "detects the DIB fixture from bytes and from a path" do
    expect(Claricle.detect(bytes.fetch(:dib))).to eq(:dib)

    Dir.mktmpdir do |dir|
      path = File.join(dir, "one_pixel.dib")
      File.binwrite(path, bytes.fetch(:dib))
      expect(Claricle::Image.from_path(path).format).to eq(:dib)
    end
  end

  describe "QR converts with every format where supported" do
    before { skip "claricle-ffi hub library not loadable" unless hub }

    it "converts QR to each supported target and reports its lossiness" do
      %i[svg emf cgm pdf png dib].each do |to|
        expect_conversion(:qr, bytes.fetch(:qr), to)
      end
    end

    it "round-trips QR through svg, cgm, pdf, png and dib byte for byte" do
      %i[svg cgm pdf png dib].each do |mid|
        forward = expect_conversion(:qr, bytes.fetch(:qr), mid)
        back = expect_conversion(mid, forward.content, :qr)
        expect(back.content).to eq(bytes.fetch(:qr))
      end
    end

    it "converts a QR-rendered PNG to QR" do
      expect(Claricle.detect(bytes.fetch(:qr))).to eq(:png)
      back = expect_conversion(:png, bytes.fetch(:qr), :qr)
      expect(back.content).to eq(bytes.fetch(:qr))
    end

    # The hub's PostScript writer reports every rectangle shape as
    # shape-approximated and refuses the projection, so QR's direct hub
    # PS/EPS targets are blocked upstream. The Ruby SVG -> PS/EPS handler
    # still reaches both formats through the QR -> SVG conversion.
    it "documents the upstream QR -> PS/EPS projection refusal and the SVG fallback" do
      qr = Claricle::Image.from_content(bytes.fetch(:qr), format: :qr)
      %i[ps eps].each do |to|
        expect { qr.convert(to: to) }
          .to raise_error(Claricle::ProjectionError, /shape-approximated/)
      end

      svg = expect_conversion(:qr, bytes.fetch(:qr), :svg)
      expect_conversion(:svg, svg.content, :ps)
      expect_conversion(:svg, svg.content, :eps)
    end

    # A QR projection consumes the drawing as a matrix, so a rasterized EMF
    # (whose shapes are no longer matrix modules) is refused upstream; the
    # other QR-produced intermediates round-trip above.
    it "documents the upstream EMF -> QR empty-matrix projection refusal" do
      emf = expect_conversion(:qr, bytes.fetch(:qr), :emf)
      expect { Claricle::Image.from_content(emf.content, format: :emf).convert(to: :qr) }
        .to raise_error(Claricle::ProjectionError, /empty-matrix/)
    end
  end

  describe "Claricle.convert on files" do
    it "converts every Ruby pair in both directions and detects each output" do
      formats = %i[svg emf eps ps]
      Dir.mktmpdir do |dir|
        formats.each do |from|
          source = File.join(dir, "source.#{from}")
          File.binwrite(source, bytes.fetch(from))

          (formats - [from]).each do |to|
            output = File.join(dir, "out-#{from}-#{to}.#{to}")
            conversion = Claricle.convert(source, to: to, output: output)

            expect(conversion.source_format).to eq(from.to_s)
            expect(conversion.target_format).to eq(to.to_s)
            expect(Claricle::Models::Conversion::LOSSINESS_LEVELS).to include(conversion.lossiness)
            expect(File.binread(output)).to eq(conversion.content)
            expect(Claricle.detect(conversion.content)).to eq(to)
          end
        end
      end
    end

    it "converts hub file pairs including the EPS target and DIB source" do
      skip "claricle-ffi hub library not loadable" unless hub

      derived_eps = expect_conversion(:pdf, bytes.fetch(:pdf), :eps).content
      pinned = {
        pdf: bytes.fetch(:pdf),
        cgm: bytes.fetch(:cgm),
        eps: derived_eps,
        png: bytes.fetch(:png),
        dib: bytes.fetch(:dib)
      }
      pairs = [
        %i[pdf eps], %i[eps pdf],
        %i[cgm eps], %i[eps cgm],
        %i[pdf cgm], %i[cgm pdf],
        %i[png dib], %i[dib png]
      ]

      Dir.mktmpdir do |dir|
        pairs.each_with_index do |(from, to), index|
          source = File.join(dir, "source#{index}.#{from}")
          output = File.join(dir, "out#{index}.#{to}")
          File.binwrite(source, pinned.fetch(from))
          conversion = Claricle.convert(source, to: to, output: output)

          expect(File.binread(output)).to eq(conversion.content)
          expect(Claricle.detect(conversion.content)).to eq(to)
          expect(Claricle::Models::Conversion::LOSSINESS_LEVELS).to include(conversion.lossiness)
        end
      end
    end
  end

  describe "documented unsupported cells" do
    it "raises UnsupportedFormat for every raster -> vector pair the hub does not carry" do
      pairs = rasters.product(vectors).reject { |from, to| hub_pair.call(from, to) }
      skip "the loaded hub matrix carries every raster -> vector pair (raster tracing)" if pairs.empty?

      pairs.each do |from, to|
        expect { Claricle::Image.from_content(bytes.fetch(from), format: from).convert(to: to) }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{from} is not supported for convert to :#{to}")
      end
    end

    it "raises UnsupportedFormat for same-format Image#convert" do
      all_formats.each do |format|
        expect { Claricle::Image.from_content(bytes.fetch(format), format: format).convert(to: format) }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{format} is not supported for convert to :#{format}")
      end
    end

    it "raises UnsupportedFormat for any conversion to wmf" do
      (all_formats - [:wmf]).each do |from|
        expect { Claricle::Image.from_content(bytes.fetch(from), format: from).convert(to: :wmf) }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{from} is not supported for convert to :wmf")
      end
    end

    it "raises InvocationError for same-format Claricle.convert on a file" do
      detected = %i[svg emf eps ps pdf cgm png wmf]
      detected << :dib if hub
      detected += codec_formats if hub

      Dir.mktmpdir do |dir|
        detected.each do |format|
          path = File.join(dir, "input.#{format}")
          File.binwrite(path, bytes.fetch(format))

          output = File.join(dir, "out.#{format}.dat")
          expect { Claricle.convert(path, to: format, output: output) }
            .to raise_error(Claricle::InvocationError, /already #{format}; nothing to convert to/)
        end
      end
    end

    it "raises UnsupportedFormat for a raster -> vector file conversion the hub does not carry" do
      pair = rasters.product(vectors).find { |from, to| !hub_pair.call(from, to) }
      skip "the loaded hub matrix carries every raster -> vector pair (raster tracing)" unless pair

      from, to = pair
      Dir.mktmpdir do |dir|
        path = File.join(dir, "input.#{from}")
        File.binwrite(path, bytes.fetch(from))

        expect { Claricle.convert(path, to: to) }
          .to raise_error(Claricle::UnsupportedFormat,
                          "format :#{from} is not supported for convert to :#{to}")
      end
    end
  end
end
