# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# Runs the real Asciidoctor extension on real fixtures. claricle does not
# depend on asciidoctor, so a `bundle exec rspec` process cannot see the gem
# through RubyGems; when it is installed, its lib directory is put on
# $LOAD_PATH directly (the highest installed version). When it is not
# installed (CI), the probe reports `missing` and the Asciidoctor examples
# skip.
module AsciidoctorProbe
  ROOT = File.expand_path("../..", __dir__)
  FIXTURES = File.join(ROOT, "spec", "fixtures")

  class << self
    def results
      @results ||= load_asciidoctor ? normalize(run_scenarios) : { "missing" => "asciidoctor" }
    end

    def available?
      !results.key?("missing")
    end

    private

    def load_asciidoctor
      return true if defined?(::Asciidoctor)

      lib = asciidoctor_lib
      return false unless lib

      begin
        $LOAD_PATH.unshift(lib)
        require "asciidoctor"
      rescue LoadError
        return false
      end
      require "claricle/asciidoctor"
      ensure_print_converters
      true
    end

    # Asciidoctor has no built-in pdf or docx converter; the real backend
    # gems are not dependencies here. A minimal converter class registered
    # for those backend names lets Asciidoctor load and convert a document
    # with that backend, so the extension's backend selection runs through
    # the real Asciidoctor conversion pipeline.
    def ensure_print_converters
      return if @converters_registered

      %w[pdf docx].each do |backend|
        Class.new(::Asciidoctor::Converter::Base) do
          register_for backend
          define_method(:convert) { |_node, _transform = nil, _opts = nil| "" }
        end
      end
      @converters_registered = true
    end

    def asciidoctor_lib
      candidates = Gem.path.flat_map do |path|
        Dir.glob(File.join(path, "gems", "asciidoctor-[0-9]*"))
      end
      chosen = candidates.filter_map do |dir|
        version = File.basename(dir).delete_prefix("asciidoctor-")
        [Gem::Version.new(version), File.join(dir, "lib")]
      rescue ArgumentError
        nil
      end.max_by(&:first)
      chosen&.last
    end

    # Round-trips through JSON so the values the examples assert are the
    # same shapes a serialized result would have (symbols become strings,
    # symbol hash keys become strings).
    def normalize(value)
      JSON.parse(JSON.generate(value))
    end

    def capture
      yield
    rescue StandardError => e
      { "error" => { "class" => e.class.name, "message" => e.message } }
    end

    def with_memory_logger
      previous = Asciidoctor::LoggerManager.logger
      logger = Asciidoctor::MemoryLogger.new
      Asciidoctor::LoggerManager.logger = logger
      yield logger
    ensure
      Asciidoctor::LoggerManager.logger = previous
    end

    def workspace
      Dir.mktmpdir do |dir|
        images = File.join(dir, "images")
        FileUtils.mkdir_p(images)
        yield dir, images
      end
    end

    def messages(logger)
      logger.messages.map { |entry| entry[:message].to_s }
    end

    def run_scenarios
      {
        "register" => register_scenario,
        "html_all_formats" => html_all_formats_scenario,
        "nonconformant_warn" => nonconformant_warn_scenario,
        "nonconformant_error" => nonconformant_error_scenario,
        "legacy_policy" => legacy_policy_scenario,
        "invalid_policy" => invalid_policy_scenario,
        "print_backends" => print_backends_scenario,
        "no_duplicate_registration" => no_duplicate_registration_scenario
      }
    end

    def register_scenario
      capture do
        require "claricle/asciidoctor"
        groups = Asciidoctor::Extensions.groups.keys.map(&:to_s)
        {
          "asciidoctor_version" => Asciidoctor::VERSION,
          "claricle_groups" => groups.count("claricle"),
          "treeprocessor" => Claricle::Asciidoctor::Treeprocessor.name,
          "conformance_error_superclass" => Claricle::Asciidoctor::ConformanceError.superclass.name,
          "conformance_error_is_claricle_error" =>
            (Claricle::Asciidoctor::ConformanceError < Claricle::Error),
          "backends" => Claricle::Asciidoctor::Treeprocessor::BACKENDS,
          "formats" => Claricle::Asciidoctor::Treeprocessor::FORMATS
        }
      end
    end

    # One document carrying all four supported input formats, under the
    # default `warn` policy. figure.svg is conformant; fig.ps and fig.eps
    # convert to conformant SVG; fig.emf converts to an SVG without a
    # viewBox, which the base profile fails and the policy reports as a
    # warning.
    def html_all_formats_scenario
      capture do
        workspace do |dir, images|
          FileUtils.cp(File.join(FIXTURES, "conform/valid.svg"), File.join(images, "figure.svg"))
          FileUtils.cp(File.join(FIXTURES, "convert/rect_and_line.ps"), File.join(images, "fig.ps"))
          FileUtils.cp(File.join(FIXTURES, "convert/rect_and_line.eps"), File.join(images, "fig.eps"))
          FileUtils.cp(File.join(FIXTURES, "convert/rect_and_line.emf"), File.join(images, "fig.emf"))
          adoc = File.join(dir, "doc.adoc")
          File.write(adoc, <<~ADOC)
            = Test
            :imagesdir: images

            image::figure.svg[SVG]

            image::fig.ps[PS]

            image::fig.eps[EPS]

            image::fig.emf[EMF]
          ADOC
          with_memory_logger do |logger|
            doc = Asciidoctor.load_file(adoc, safe: :unsafe)
            html = doc.convert
            {
              "blocks" => doc.find_by(context: :image).map do |block|
                { "target" => block.attr("target"),
                  "receipt" => block.attr("claricle-receipt"),
                  "legacy_receipt" => block.attr("vectory-receipt") }
              end,
              "warnings" => messages(logger),
              "html_has_svg_target" => html.include?("images/claricle/figure.svg/html/figure.svg"),
              "html_has_emf_target" => html.include?("images/claricle/fig.emf/html/fig.svg"),
              "receipts" => %w[figure.svg fig.ps fig.eps fig.emf].to_h do |name|
                path = File.join(images, "claricle", name, "html", "receipt.json")
                [name, File.exist?(path) ? JSON.parse(File.read(path)) : nil]
              end,
              "files" => Dir.glob(File.join(dir, "**", "*")).filter_map do |path|
                path.delete_prefix("#{dir}/") if File.file?(path)
              end.sort
            }
          end
        end
      end
    end

    def nonconformant_warn_scenario
      capture do
        workspace do |dir, images|
          FileUtils.cp(File.join(FIXTURES, "convert/rect_and_line.svg"), File.join(images, "bad.svg"))
          adoc = File.join(dir, "doc.adoc")
          File.write(adoc, "= Test\n:imagesdir: images\n\nimage::bad.svg[Bad]\n")
          with_memory_logger do |logger|
            doc = Asciidoctor.load_file(adoc, safe: :unsafe)
            doc.convert
            block = doc.find_by(context: :image).first
            {
              "target" => block.attr("target"),
              "receipt" => block.attr("claricle-receipt"),
              "warnings" => messages(logger),
              "receipt_body" => JSON.parse(File.read(block.attr("claricle-receipt")))
            }
          end
        end
      end
    end

    def nonconformant_error_scenario
      capture do
        workspace do |dir, images|
          FileUtils.cp(File.join(FIXTURES, "convert/rect_and_line.svg"), File.join(images, "bad.svg"))
          adoc = File.join(dir, "doc.adoc")
          File.write(adoc, <<~ADOC)
            = Test
            :imagesdir: images
            :claricle-conformance: error

            image::bad.svg[Bad]
          ADOC
          begin
            Asciidoctor.load_file(adoc, safe: :unsafe).convert
            { "raised" => nil }
          rescue StandardError => e
            { "raised" => { "class" => e.class.name, "message" => e.message } }
          end
        end
      end
    end

    def legacy_policy_scenario
      capture do
        workspace do |dir, images|
          FileUtils.cp(File.join(FIXTURES, "convert/rect_and_line.svg"), File.join(images, "bad.svg"))
          error_adoc = File.join(dir, "error.adoc")
          File.write(error_adoc, <<~ADOC)
            = Test
            :imagesdir: images
            :vectory-conformance: error

            image::bad.svg[Bad]
          ADOC
          warn_adoc = File.join(dir, "warn.adoc")
          File.write(warn_adoc, <<~ADOC)
            = Test
            :imagesdir: images
            :vectory-conformance: warn

            image::bad.svg[Bad]
          ADOC
          error_result = begin
            Asciidoctor.load_file(error_adoc, safe: :unsafe).convert
            nil
          rescue StandardError => e
            { "class" => e.class.name, "message" => e.message }
          end
          warn_result = with_memory_logger do |logger|
            doc = Asciidoctor.load_file(warn_adoc, safe: :unsafe)
            doc.convert
            { "warnings" => messages(logger),
              "target" => doc.find_by(context: :image).first.attr("target") }
          end
          { "error_policy" => error_result, "warn_policy" => warn_result }
        end
      end
    end

    def invalid_policy_scenario
      capture do
        workspace do |dir, images|
          FileUtils.cp(File.join(FIXTURES, "conform/valid.svg"), File.join(images, "figure.svg"))
          { "claricle-conformance" => "bogus", "vectory-conformance" => "bogus" }.to_h do |attr, value|
            adoc = File.join(dir, "#{attr}.adoc")
            File.write(adoc, "= Test\n:imagesdir: images\n:#{attr}: #{value}\n\n" \
                             "image::figure.svg[Figure]\n")
            outcome = begin
              Asciidoctor.load_file(adoc, safe: :unsafe).convert
              nil
            rescue StandardError => e
              { "class" => e.class.name, "message" => e.message }
            end
            [attr, outcome]
          end
        end
      end
    end

    def print_backends_scenario
      capture do
        %w[pdf docx].to_h do |backend|
          result = workspace do |dir, images|
            FileUtils.cp(File.join(FIXTURES, "conform/valid.svg"), File.join(images, "figure.svg"))
            adoc = File.join(dir, "doc.adoc")
            File.write(adoc, "= Test\n:imagesdir: images\n\nimage::figure.svg[Figure]\n")
            doc = Asciidoctor.load_file(adoc, safe: :unsafe, backend: backend)
            doc.convert
            block = doc.find_by(context: :image).first
            receipt = block.attr("claricle-receipt")
            {
              "backend" => doc.backend,
              "target" => block.attr("target"),
              "receipt" => receipt,
              "legacy_receipt" => block.attr("vectory-receipt"),
              "receipt_body" => JSON.parse(File.read(receipt)),
              "files" => Dir.glob(File.join(images, "claricle/figure.svg/print/*"))
                            .map { |path| File.basename(path) }.sort
            }
          end
          [backend, result]
        end
      end
    end

    def no_duplicate_registration_scenario
      capture do
        require "claricle/asciidoctor"
        workspace do |dir, images|
          FileUtils.cp(File.join(FIXTURES, "conform/valid.svg"), File.join(images, "figure.svg"))
          adoc = File.join(dir, "doc.adoc")
          File.write(adoc, "= Test\n:imagesdir: images\n\nimage::figure.svg[Figure]\n")
          doc = Asciidoctor.load_file(adoc, safe: :unsafe)
          doc.convert
          block = doc.find_by(context: :image).first
          {
            "claricle_groups" => Asciidoctor::Extensions.groups.keys.map(&:to_s).count("claricle"),
            "target" => block.attr("target"),
            "nested" => block.attr("target").include?("claricle/figure.svg/html/claricle")
          }
        end
      end
    end
  end
end
