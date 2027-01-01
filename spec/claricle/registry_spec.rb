# frozen_string_literal: true

require "open3"

require_relative "../support/pdf_builder"

RSpec.describe "Claricle::Registry" do
  registry = Claricle.const_get(:Registry)
  base = Claricle.const_get(:Handlers).const_get(:Base)
  hub = Claricle::Native.available?
  codec_formats = %i[jpeg webp tiff gif bmp avif jxl heic]
  all_formats = (%i[cgm dib emf eps pdf png ps qr svg wmf] + codec_formats).sort
  # The gem formats the loaded hub matrix carries. The hub's single `ps` is
  # the gem's :ps and :eps spellings. A library that predates the raster
  # codec lane carries no matrix rows for them, and one built before WMF
  # carries no wmf row.
  carried = if (matrix = Claricle::Native.matrix)
              matrix.keys.flat_map { |format| format == :ps ? %i[ps eps] : [format] }
            else
              []
            end
  ruby_formats = %i[cgm emf eps pdf png ps svg wmf]

  # Real subclasses, never doubles: the map derives from supported_formats,
  # so a double would prove nothing about the derivation.
  handler = lambda do |*formats|
    Class.new(base) { formats(*formats) }
  end

  # Item 01 asserted the registry shipped empty. Item 02 fills it, so the
  # replacement pins the exact set and its owning classes -- "every listed
  # class appears" would pass for any incomplete list, which is the one
  # failure mode that requiring from registry.rb cannot catch.
  describe "what ships registered" do
    it "lists exactly the handler classes it names" do
      handlers = Claricle.const_get(:Handlers)

      expect(registry.const_get(:HANDLER_CLASSES))
        .to eq([handlers.const_get(:Avif), handlers.const_get(:Bmp),
                handlers.const_get(:Cgm), handlers.const_get(:Dib),
                handlers.const_get(:Gif), handlers.const_get(:Heic),
                handlers.const_get(:Jpeg), handlers.const_get(:Jxl),
                handlers.const_get(:Metafile), handlers.const_get(:Pdf),
                handlers.const_get(:Png), handlers.const_get(:Postscript),
                handlers.const_get(:Qr), handlers.const_get(:Svg),
                handlers.const_get(:Tiff), handlers.const_get(:Webp),
                handlers.const_get(:Wmf)])
    end

    it "exposes exactly the formats those handlers declare" do
      expect(registry.formats).to eq(hub ? all_formats : ruby_formats)
    end

    # Ownership, not membership: a format list alone would pass a handler
    # registered against the wrong class.
    it "maps each format to its owning handler" do
      handlers = Claricle.const_get(:Handlers)

      expect(registry.handler_for(:avif)).to be(handlers.const_get(:Avif))
      expect(registry.handler_for(:bmp)).to be(handlers.const_get(:Bmp))
      expect(registry.handler_for(:cgm)).to be(handlers.const_get(:Cgm))
      expect(registry.handler_for(:dib)).to be(handlers.const_get(:Dib))
      expect(registry.handler_for(:emf)).to be(handlers.const_get(:Metafile))
      expect(registry.handler_for(:eps)).to be(handlers.const_get(:Postscript))
      expect(registry.handler_for(:gif)).to be(handlers.const_get(:Gif))
      expect(registry.handler_for(:heic)).to be(handlers.const_get(:Heic))
      expect(registry.handler_for(:jpeg)).to be(handlers.const_get(:Jpeg))
      expect(registry.handler_for(:jxl)).to be(handlers.const_get(:Jxl))
      expect(registry.handler_for(:pdf)).to be(handlers.const_get(:Pdf))
      expect(registry.handler_for(:png)).to be(handlers.const_get(:Png))
      expect(registry.handler_for(:ps)).to be(handlers.const_get(:Postscript))
      expect(registry.handler_for(:qr)).to be(handlers.const_get(:Qr))
      expect(registry.handler_for(:svg)).to be(handlers.const_get(:Svg))
      expect(registry.handler_for(:tiff)).to be(handlers.const_get(:Tiff))
      expect(registry.handler_for(:webp)).to be(handlers.const_get(:Webp))
      expect(registry.handler_for(:wmf)).to be(handlers.const_get(:Wmf))
    end

    # Derived, so it cannot advertise an operation still on Base. emf, pdf,
    # png, svg, eps and ps all implement conform; emf, eps, ps and svg all
    # now have a real convert edge (item 04); pdf and png gain the native
    # hub convert lane when the hub library is loadable, and the hub-only
    # formats (dib, qr and the eight raster codec formats) convert only
    # then; cgm always converts to pdf in Ruby -- these rows are what prove
    # this is not just "always [:inspect]".
    it "reports only the capabilities each handler has implemented" do
      expect(registry.capabilities_for(:cgm)).to eq(%i[inspect conform convert])
      expect(registry.capabilities_for(:emf)).to eq(%i[inspect conform convert])
      expect(registry.capabilities_for(:eps)).to eq(%i[inspect conform convert])
      expect(registry.capabilities_for(:pdf)).to eq(hub ? %i[inspect conform convert] : %i[inspect conform])
      expect(registry.capabilities_for(:png)).to eq(hub ? %i[inspect conform convert] : %i[inspect conform])
      expect(registry.capabilities_for(:ps)).to eq(%i[inspect conform convert])
      expect(registry.capabilities_for(:svg)).to eq(%i[inspect conform convert repair])
      expect(registry.capabilities_for(:wmf)).to eq(hub ? %i[inspect convert] : %i[inspect])
      (%i[dib qr] + codec_formats).each do |format|
        expect(registry.capabilities_for(format)).to eq(hub ? %i[convert] : [])
      end
    end

    # Derived from the handler, same as capabilities_for -- emf declares
    # convert_to :svg, :eps, :ps; svg now declares convert_to :eps, :ps, :emf;
    # postscript.rb declares the union :svg, :emf, :eps, :ps for BOTH eps and
    # ps (one class owns both formats), so convert_targets_for subtracts the
    # image's own format (registry.rb) -- :eps sees :svg/:emf/:ps, never :eps.
    #
    # With the native hub lane loadable, the hub's matrix adds its targets
    # after the declared ones. The hub advertises every pair between the
    # formats its matrix carries, except that nothing converts to WMF (a
    # source-only format) and same-format conversion is refused. A library
    # that predates a format (the raster codec lane, or WMF) carries no row
    # for it, so its targets stay empty.
    it "reports each handler's declared convert targets" do
      if hub
        all_formats.each do |format|
          targets = registry.convert_targets_for(format)
          if carried.include?(format)
            expected = carried - [:wmf, format]
            expect(targets.sort).to eq(expected.sort),
                                    "#{format} advertises #{targets.inspect}, expected #{expected.inspect}"
          else
            expect(targets).to eq([]), "#{format} is not in the loaded hub matrix, so it has no targets"
          end
          expect(targets).not_to include(format, :wmf)
        end
      else
        expect(registry.convert_targets_for(:emf)).to eq(%i[svg eps ps])
        expect(registry.convert_targets_for(:eps)).to eq(%i[svg emf ps])
        expect(registry.convert_targets_for(:png)).to eq([])
        expect(registry.convert_targets_for(:ps)).to eq(%i[svg emf eps])
        expect(registry.convert_targets_for(:svg)).to eq(%i[eps ps emf])
        expect(registry.convert_targets_for(:pdf)).to eq([])
        expect(registry.convert_targets_for(:cgm)).to eq(%i[pdf])
        expect(registry.convert_targets_for(:dib)).to eq([])
        expect(registry.convert_targets_for(:qr)).to eq([])
        expect(registry.convert_targets_for(:wmf)).to eq([])
        expect(registry.convert_targets_for(:jpeg)).to eq([])
        expect(registry.convert_targets_for(:webp)).to eq([])
        expect(registry.convert_targets_for(:tiff)).to eq([])
        expect(registry.convert_targets_for(:gif)).to eq([])
        expect(registry.convert_targets_for(:bmp)).to eq([])
        expect(registry.convert_targets_for(:avif)).to eq([])
        expect(registry.convert_targets_for(:jxl)).to eq([])
        expect(registry.convert_targets_for(:heic)).to eq([])
      end
    end
  end

  # stub_const restores a constant with const_set, which makes it public
  # again. Without this the privacy examples below would fail depending on
  # execution order rather than on the code.
  around do |example|
    example.run
  ensure
    registry.send(:private_constant, :HANDLERS)
  end

  describe "the derived map" do
    it "is frozen" do
      expect(registry.const_get(:HANDLERS)).to be_frozen
    end

    # On a locally built map: if the freeze regressed, mutating the real
    # one would contaminate every later example.
    it "refuses mutation" do
      map = registry.send(:build, [handler.call(:png)])
      expect { map[:svg] = base }.to raise_error(FrozenError)
    end

    # Through Registry.formats, not the raw hash: asserting map.keys.sort
    # would pass even if formats stopped sorting. Declared in reverse so
    # sorted output cannot pass by accident either.
    it "reports every declared format, sorted" do
      stub_const("#{registry}::HANDLERS", registry.send(:build, [handler.call(:svg, :png)]))
      expect(registry.formats).to eq(%i[png svg])
    end

    # Through Registry.profiles_for, not the raw declaration: asserting
    # `handler.supported_profiles.sort` would pass even if profiles_for
    # stopped sorting. Declared in reverse so sorted output cannot pass
    # by accident.
    it "reports one format's profiles, sorted" do
      reversed = Class.new(base) do
        formats(:svg)
        profiles(:svg_1_2_rfc, :metanorma, :base)
      end
      stub_const("#{registry}::HANDLERS", registry.send(:build, [reversed]))

      expect(registry.profiles_for(:svg)).to eq(%i[base metanorma svg_1_2_rfc])
    end

    # The union, not one handler's own list: a format with no profiles must
    # not truncate what another format contributes, and a name two formats
    # share must not appear twice.
    it "reports every format's profiles, deduplicated and sorted" do
      svg_like = Class.new(base) do
        formats(:svg)
        profiles(:metanorma, :base)
      end
      png_like = Class.new(base) do
        formats(:png)
        profiles(:base, :strict)
      end
      stub_const("#{registry}::HANDLERS", registry.send(:build, [svg_like, png_like]))

      expect(registry.profiles).to eq(%i[base metanorma strict])
    end

    # Each key's exact owner: asserting only that the two differ would pass
    # with the owners swapped.
    it "routes each format to the class that declared it" do
      png = handler.call(:png)
      svg = handler.call(:svg, :svgz)
      stub_const("#{registry}::HANDLERS", registry.send(:build, [png, svg]))
      expect(registry.handler_for(:png)).to eq(png)
      expect(registry.handler_for(:svg)).to eq(svg)
      expect(registry.handler_for(:svgz)).to eq(svg)
      expect(registry.formats).to eq(%i[png svg svgz])
    end

    # One immutable owner per format, so a second claim is a defect rather
    # than a last-one-wins.
    it "refuses two handlers claiming the same format, naming both" do
      first = handler.call(:png)
      second = handler.call(:png)
      raised = nil
      begin
        registry.send(:build, [first, second])
      rescue Claricle::Error => e
        raised = e
      end
      expect(raised).to be_a(Claricle::Error)
      expect(raised.message).to include("duplicate handler for :png")
      expect(raised.message).to include(first.to_s).and include(second.to_s)
    end
  end

  describe "handler_for" do
    it "raises UnsupportedFormat naming the format" do
      expect { registry.handler_for(:qoi) }
        .to raise_error(Claricle::UnsupportedFormat, /format :qoi is not supported/)
    end

    it "raises something callers can rescue as Claricle::Error" do
      expect { registry.handler_for(:qoi) }.to raise_error(Claricle::Error)
    end
  end

  describe "UnsupportedFormat's message" do
    # Positional operation, per 01-core.md:21. Keyword-only would make a
    # caller following the settled contract raise ArgumentError, which the
    # runner maps to 4 instead of 3.
    it "builds each form exactly" do
      expect(Claricle::UnsupportedFormat.new(:wmf).message)
        .to eq("format :wmf is not supported")
      expect(Claricle::UnsupportedFormat.new(:wmf, :convert).message)
        .to eq("format :wmf is not supported for convert")
      expect(Claricle::UnsupportedFormat.new(:wmf, :convert, target: :svg).message)
        .to eq("format :wmf is not supported for convert to :svg")
    end

    # A target alone reads as nonsense -- "not supported to :svg" -- so it
    # is dropped rather than rendered.
    it "ignores a target given without an operation" do
      expect(Claricle::UnsupportedFormat.new(:wmf, target: :svg).message)
        .to eq("format :wmf is not supported")
    end

    # Supplied and absent are different things, and both falsey values
    # are supplied. Truthiness hid `false`; checking for nil then hid
    # `nil`, which is what a caller who forgot `--to` actually sends.
    it "names every supplied target and omits only an absent one" do
      expect(Claricle::UnsupportedFormat.new(:wmf, :convert, target: false).message)
        .to eq("format :wmf is not supported for convert to false")
      expect(Claricle::UnsupportedFormat.new(:wmf, :convert, target: nil).message)
        .to eq("format :wmf is not supported for convert to nil")
      expect(Claricle::UnsupportedFormat.new(:wmf, :convert).message)
        .to eq("format :wmf is not supported for convert")
    end
  end

  # The plan's claim is that registry.rb owns its dependencies, so there is
  # no require order for the entry point to get wrong. The suite cannot
  # check that -- spec_helper loads claricle, which pulls in errors first --
  # so these load each file alone in a fresh process.
  describe "loading a file on its own" do
    lib = File.expand_path("../../lib", __dir__)

    # Open3.capture3 keeps stdout and stderr as separate streams, so a
    # stray stderr line -- rubygems or git chattering outside a clean
    # checkout, a deprecation warning, anything unrelated to the script's
    # own output -- can never land inside the string these examples
    # compare with eq. Merging the streams (the previous `err: %i[child
    # out]` form) made every exact-match assertion here fail on any such
    # line, in whatever position it happened to arrive.
    run = lambda do |script|
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I#{lib}", "-e", script)
      [status.success?, stdout, stderr]
    end

    it "loads registry.rb without the entry point" do
      ok, output, stderr = run.call('require "claricle/registry"; ' \
                                    "print Claricle.const_get(:Registry).formats.inspect")
      expect(ok).to be(true), "subprocess failed: #{output}\nSTDERR: #{stderr}"
      expected = hub ? all_formats : ruby_formats
      expect(output).to eq(expected.inspect)
    end

    it "loads the PostScript delegate only when an inspection needs it" do
      ok, output, stderr = run.call(<<~RUBY)
        require "claricle"
        before = Eikogram.const_defined?(:Ps, false)
        source = ["%!PS-Adobe-3.0", "%%BoundingBox: 0 0 100 50",
                  "%%EndComments"].join("\\n") + "\\n"
        image = Claricle::Image.from_content(source, format: :ps)
        after_image = Eikogram.const_defined?(:Ps, false)
        width = image.inspection.width
        after_inspection = Eikogram.const_defined?(:Ps, false)
        print [before, after_image, after_inspection, width].inspect
      RUBY

      expect(ok).to be(true), "subprocess failed: #{output}\nSTDERR: #{stderr}"
      expect(output).to eq("[false, false, true, 100.0]")
    end

    # The same shape for pdfrb. `require "eikogram-pdf"` sits inside the
    # inspection path rather than at the top of the handler file, because
    # registry.rb requires every handler eagerly -- measured, best of 9
    # on a monotonic clock, a top-level require costs ~43 ms on every
    # `claricle version` and every `--help`, for a delegate most
    # invocations never touch.
    #
    # A constant probe rather than $LOADED_FEATURES: a constant cannot be
    # defined by a require that did not happen.
    it "loads the pdfrb delegate only when an inspection needs it" do
      pdf = PdfBuilder.path(name: "lazy")
      ok, output, stderr = run.call(<<~RUBY)
        require "claricle"
        before = Eikogram.const_defined?(:Pdf, false)
        image = Claricle::Image.from_path(#{pdf.inspect})
        after_image = Eikogram.const_defined?(:Pdf, false)
        pages = image.inspection.meta["pages"]
        print [before, after_image, Eikogram.const_defined?(:Pdf, false), pages].inspect
      RUBY

      expect(ok).to be(true), "subprocess failed: #{output}\nSTDERR: #{stderr}"
      expect(output).to eq("[false, false, true, 1]")
    end

    it "loads handlers/base.rb without the entry point" do
      ok, output, stderr = run.call(<<~RUBY)
        require "claricle/handlers/base"
        base = Claricle.const_get(:Handlers).const_get(:Base)
        image = Struct.new(:format).new(:png)
        begin
          Class.new(base).new.inspection(image)
        rescue Claricle::UnsupportedFormat => e
          print e.message
        end
      RUBY
      expect(ok).to be(true), "subprocess failed: #{output}\nSTDERR: #{stderr}"
      expect(output).to eq("format :png is not supported for inspect")
    end

    # Privacy declared where each constant is defined, not only in the
    # entry point: this require path is supported, and it used to leave
    # these internals public until claricle.rb happened to run.
    it "ships them private when loaded on their own too" do
      ok, output, stderr = run.call(<<~RUBY)
        require "claricle/registry"
        require "claricle/handlers/base"
        probes = [
          -> { Claricle::Registry }, -> { Claricle::Handlers },
          -> { Claricle::Detector }, -> { Claricle::EpsHeader },
          -> { Claricle::ReservedNamespace }, -> { Claricle::AttributeDefaults },
          -> { Claricle::AttributeReferences }
        ]
        print(probes.map do |probe|
          probe.call
          "public"
        rescue NameError => e
          e.message.include?("private constant") ? "private" : "missing"
        end.join(","))
      RUBY
      expect(ok).to be(true), "subprocess failed: #{output}\nSTDERR: #{stderr}"
      expect(output).to eq((["private"] * 7).join(","))
    end

    # The privacy examples below cannot prove privacy on their own: the
    # around hook re-privatises HANDLERS after every example, so once one
    # example has run the suite has established what the code is supposed
    # to. A process that only requires the gem has no such help.
    it "ships every one of them private" do
      ok, output, stderr = run.call(<<~RUBY)
        require "claricle"
        probes = [
          -> { Claricle::Registry }, -> { Claricle::Handlers },
          -> { Claricle.const_get(:Registry)::HANDLERS },
          -> { Claricle.const_get(:Registry)::HANDLER_CLASSES },
          -> { Claricle.const_get(:Handlers)::Base }
        ]
        print(probes.map do |probe|
          probe.call
          "public"
        rescue NameError => e
          e.message.include?("private constant") ? "private" : "missing"
        end.join(","))
      RUBY
      expect(ok).to be(true), "subprocess failed: #{output}\nSTDERR: #{stderr}"
      expect(output).to eq((["private"] * 5).join(","))
    end
  end

  describe "visibility" do
    # Privacy is not transitive in Ruby: reaching the outer module must not
    # hand over what is nested inside it.
    it "keeps Registry and Handlers private" do
      expect { Claricle::Registry }.to raise_error(NameError, /private constant/)
      expect { Claricle::Handlers }.to raise_error(NameError, /private constant/)
    end

    it "keeps their nested constants private too" do
      expect { registry::HANDLERS }.to raise_error(NameError, /private constant/)
      expect { registry::HANDLER_CLASSES }.to raise_error(NameError, /private constant/)
      expect { Claricle.const_get(:Handlers)::Base }
        .to raise_error(NameError, /private constant/)
    end
  end
end
