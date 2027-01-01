# frozen_string_literal: true

require "fileutils"
require "stringio"
require "timeout"
require "tmpdir"
require "yaml"
require "claricle/backends"

# Asserts that a snippet or claim is still IN the README, so renaming
# `image.format` to `image.formatt` in the docs turns these red instead of
# leaving replica examples green. Instance methods, not module functions:
# both read `readme`, the `let` defined below alongside `include
# DocumentationExamples`, and `expect` is only available inside a running
# example. A top-level module here, not a `def` in the describe body: both
# helpers take an argument -- a `let` has no arity, and a bare `def` would
# leak onto Object.
module DocumentationExamples
  # Whole lines, not substrings: asserting "image.format" would still pass
  # if the doc said "image.formatt".
  def shows(snippet)
    lines = readme.lines.map(&:strip)
    expect(lines).to include(snippet), "README no longer shows the line: #{snippet}"
  end

  # `shows` is for a code line, which the README never wraps. Prose is
  # hard wrapped, so a sentence is matched with its wrap points left free.
  # Each word is escaped, so backticks and punctuation inside the claim
  # stay literal.
  def claims(sentence)
    pattern = /#{sentence.split.map { |word| Regexp.escape(word) }.join('\s+')}/
    expect(readme).to match(pattern), "README no longer claims: #{sentence}"
  end

  # The lines the README prints under `$ <command>`, up to the next
  # prompt, blank line or block delimiter.
  def transcript(command)
    lines = readme.lines(chomp: true)
    start = lines.index("$ #{command}")
    expect(start).not_to be_nil, "README no longer shows: $ #{command}"
    lines[(start + 1)..].take_while { |line| !line.empty? && line != "----" && !line.start_with?("$ ") }
  end

  # The CLI's stdout lines and exit code for one in-process invocation.
  def run_cli(*argv)
    previous_stdout = $stdout
    $stdout = StringIO.new
    code = Claricle::Cli::Runner.run(argv, output: StringIO.new)
    [$stdout.string.lines(chomp: true), code]
  ensure
    $stdout = previous_stdout
  end
end

RSpec.describe "the documentation" do
  include DocumentationExamples

  root = File.expand_path("../..", __dir__)

  # `let`, not describe-scope locals: a local here is shared by closure
  # across every example, so assigning one inside an example silently
  # rebinds it for the rest of the file -- that happened in models_spec
  # and broke fifteen unrelated examples. They are also eager I/O at load
  # time, where a missing fixture fails while the file loads rather than
  # in the example that names it.
  let(:readme) { File.read(File.join(root, "README.adoc")) }
  let(:png) { File.binread(File.join(root, "spec/fixtures/detector/valid.png")) }
  let(:wmf) { File.binread(File.join(root, "spec/fixtures/detector/std.wmf")) }

  # Each example asserts the expression it runs is still IN the README.
  # Without that these are replicas: renaming image.format to image.formatt
  # in the docs would leave them green. `shows` and `claims` live in
  # `spec/support/documentation_examples.rb` and read `readme` above.

  describe "the examples in Usage" do
    it "detects from bytes and from an IO" do
      shows('Claricle.detect(File.binread("logo.png"))   # => :png')
      shows('File.open("logo.png", "rb") { |io| Claricle.detect(io) } # => :png')
      expect(Claricle.detect(png)).to eq(:png)
      Tempfile.create(["logo", ".png"]) do |file|
        file.binmode
        file.write(png)
        file.flush
        File.open(file.path, "rb") { |io| expect(Claricle.detect(io)).to eq(:png) }
      end
    end

    it "builds an Image from a path and reads its format and content" do
      Tempfile.create(["logo", ".png"]) do |file|
        file.binmode
        file.write(png)
        file.flush
        shows('image = Claricle::Image.from_path("logo.png")')
        shows("image.format    # => :png")
        shows("image.content   # read lazily, once")
        image = Claricle::Image.from_path(file.path)
        expect(image.format).to eq(:png)
        expect(image.content).to eq(png)
      end
    end

    it "yields a real path for a content-born image" do
      shows("Claricle::Image.from_content(bytes, format: :png).with_path do |path|")
      seen = nil
      Claricle::Image.from_content(png, format: :png).with_path do |path|
        seen = path
        expect(File.exist?(path)).to be(true)
      end
      expect(File.exist?(seen)).to be(false)
    end

    # Both halves of the claim: the yielded source is the open file, and
    # the file is not slurped to produce it. The class is asserted, not
    # just the bytes -- a StringIO over the whole file reads the same
    # and costs the whole file, which is the opposite of the claim.
    it "yields the open file for a path-born image, reading nothing else" do
      shows('Claricle::Image.from_path("logo.svg").with_source do |source|')
      Tempfile.create(["logo", ".png"]) do |file|
        file.binmode
        file.write(png)
        file.flush
        expect(File).not_to receive(:binread)

        # The read comes back out of the block: expectations inside one
        # that is never called assert nothing at all.
        prefix = Claricle::Image.from_path(file.path).with_source do |source|
          expect(source).to be_a(File)
          source.read(8)
        end

        expect(prefix).to eq(png[0, 8])
      end
    end

    it "distinguishes UnknownFormat from UnsupportedFormat, as documented" do
      # Anchored to the affirmative wording, not just the class name: a
      # negated sentence ("does not raise `Claricle::UnknownFormat`")
      # would still satisfy an unanchored version of these regexes.
      expect(readme).to match(/no known signature raise `Claricle::UnknownFormat`/)
      expect(readme).to match(/recognised but unsupported for the requested operation\s+raises\s+`Claricle::UnsupportedFormat`/)
      expect { Claricle.detect("not an image") }.to raise_error(Claricle::UnknownFormat)
      # WMF has a handler and inspects; conform is the operation its
      # handler does not implement.
      expect { Claricle::Image.from_content(wmf).conformance_report }
        .to raise_error(Claricle::UnsupportedFormat)
    end
  end

  # The transcripts are pasted output, so nothing but running the command
  # notices when a handler lands and the paste goes stale.
  describe "the CLI transcripts" do
    it "shows the formats matrix the CLI prints" do
      skip "README records the build without the native hub lane" if Claricle::Native.available?

      expect(transcript("claricle formats")).to eq(run_cli("formats").first)
      expect(transcript("claricle formats --json")).to eq(run_cli("formats", "--json").first)
    end

    it "shows the repair summary the CLI prints" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "diagram.svg"),
                   %(<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64">) +
                   %(<rect width="64" height="64"/></svg>))
        Dir.chdir(dir) do
          lines, code = run_cli("repair", "diagram.svg", "--output", "diagram.fixed.svg")
          shown = transcript("claricle repair diagram.svg --output diagram.fixed.svg")
          expect(shown).to eq(lines)
          expect(code).to eq(0)
        end
      end
    end

    it "shows the conversion summary the CLI prints, lossiness included" do
      fixtures = File.join(root, "spec/fixtures/convert")

      Dir.mktmpdir do |dir|
        FileUtils.cp(File.join(fixtures, "rect_and_line.emf"), dir)
        FileUtils.cp(File.join(fixtures, "gradient_linear.svg"), dir)
        Dir.chdir(dir) do
          expect(transcript("claricle convert rect_and_line.emf --to svg"))
            .to eq(run_cli("convert", "rect_and_line.emf", "--to", "svg").first)
          expect(transcript("claricle convert gradient_linear.svg --to emf"))
            .to eq(run_cli("convert", "gradient_linear.svg", "--to", "emf").first)
        end
      end
    end

    it "shows the conformance verdicts and the exit code they produce" do
      fixtures = File.join(root, "spec/fixtures/conform")

      Dir.mktmpdir do |dir|
        FileUtils.cp(File.join(fixtures, "valid.svg"), dir)
        FileUtils.cp(File.join(fixtures, "no_viewbox.svg"), dir)
        Dir.chdir(dir) do
          lines, code = run_cli("conform", "valid.svg", "no_viewbox.svg")
          shown = transcript('claricle conform valid.svg no_viewbox.svg; echo "exit: $?"')
          expect(shown).to eq([*lines, "exit: #{code}"])
        end
      end
    end
  end

  describe "what the README claims" do
    # The verdict alone pins nothing here. A 70-byte PNG settles after
    # its 8-byte signature, so a spec that only checked the returned
    # format would stay green whether detection drained the IO, stopped
    # on the byte that settled it, or stopped on the allowance. Where
    # the IO is left afterward is the part the README makes a claim
    # about, so that is what these assert.
    describe "how far detection reads an IO" do
      let(:bound) { Claricle.const_get(:Detector)::MAX_PROBE_BYTES }

      it "reads to the allowance even once the format has settled" do
        claims("A file or a `StringIO` hands over the whole allowance at once")
        io = StringIO.new(png + ("x" * (bound + 1_000)).b)
        expect(Claricle.detect(io)).to eq(:png)
        expect(io.pos).to eq(bound)
        expect(io.eof?).to be(false)
      end

      it "stops on the allowance when nothing ever settles it" do
        claims("the IO sits mid-stream and `eof?` is false")
        io = StringIO.new(("\x00" * (bound + 1_000)).b)
        expect { Claricle.detect(io) }.to raise_error(Claricle::UnknownFormat)
        expect(io.pos).to eq(bound)
        expect(io.eof?).to be(false)
      end

      # A real pipe rather than a StringIO with `readpartial` stubbed:
      # the claim is about an IO that hands over only what has arrived,
      # and a stub would restate the assumption instead of testing it.
      # The writer stays open, so a read that waited for the full
      # allowance would block forever -- Timeout turns that regression
      # into a failure rather than a hung suite.
      it "settles a short complete image without waiting for a pipe to close" do
        claims("A pipe or a socket hands over what has arrived")
        reader, writer = IO.pipe
        reader.binmode
        writer.binmode
        writer.write(png)
        expect(Timeout.timeout(5) { Claricle.detect(reader) }).to eq(:png)
      ensure
        writer&.close
        reader&.close
      end
    end

    # detector_spec already pins the behaviour, so the `claims` line is
    # what makes this more than a replica of it: deleting the README
    # sentence has to go red, not just changing the detector.
    it "admits that an SVG is only detected with its namespace" do
      claims("An SVG is recognised only when its root carries the SVG namespace")
      expect { Claricle.detect(%(<svg width="10" height="10"/>)) }
        .to raise_error(Claricle::UnknownFormat)
    end

    # A `claims` pin only proves the sentence is still IN the README.
    # Running `conform` on a conformant and a nonconformant SVG proves the
    # exit codes it promises are the ones the CLI returns.
    it "reaches exit 0 and exit 1 through conform" do
      claims("0 and 1 are reachable end to end for every format with a conformance handler")
      shows("| 1 | The file is not conformant")

      conform_fixtures = File.join(root, "spec/fixtures/conform")

      previous_stdout = $stdout
      $stdout = StringIO.new

      Dir.mktmpdir do |dir|
        FileUtils.cp(File.join(conform_fixtures, "valid.svg"), File.join(dir, "a.svg"))
        Dir.chdir(dir) do
          expect(Claricle::Cli::Runner.run(%w[conform a.svg], output: StringIO.new)).to eq(0)
        end
      end

      Dir.mktmpdir do |dir|
        FileUtils.cp(File.join(conform_fixtures, "no_viewbox.svg"), File.join(dir, "a.svg"))
        Dir.chdir(dir) do
          expect(Claricle::Cli::Runner.run(%w[conform a.svg], output: StringIO.new)).to eq(1)
        end
      end
    ensure
      $stdout = previous_stdout
    end

    # A mapped command is documented under the name users type, not the
    # method behind it. Flag aliases (-h, --tree) are Thor's, not commands.
    # The registry keys ARE the command names now. This used to invert
    # `Cli.map` to translate `inspect_file` back to `inspect`; the
    # command is re-keyed at the source, so there is no alias left to
    # resolve and that branch would be dead code.
    #
    # `[\w-]+`, not `\w+`: a dash ends `\w`, so documenting the rejected
    # `claricle inspect-file` would have been captured as `inspect` and
    # passed both checks below.
    def self.cli_command_names
      Claricle::Cli.all_commands.keys
    end

    it "lists no command the CLI does not have" do
      documented = readme.scan(/`claricle ([\w-]+)/).flatten.uniq
      expect(documented).not_to be_empty
      expect(self.class.cli_command_names).to include(*documented)
    end

    # The other direction, which the check above cannot make: a command we
    # ship and never documented. Thor's own built-ins are excluded because
    # they are Thor's to name -- the README used to reproduce `help`
    # verbatim, and that block silently went stale when Thor 1.5 added
    # `tree` to output we do not control.
    it "documents every command Claricle itself defines" do
      ours = self.class.cli_command_names - Thor.all_commands.keys
      documented = readme.scan(/`claricle ([\w-]+)/).flatten.uniq

      expect(ours - documented).to be_empty
    end

    # Assert what the note SAYS before exempting it: stripping it first
    # would let it be reversed to "compression now works" and still pass.
    # Tied to compression specifically: an unrelated negative sentence
    # elsewhere plus "compression now works" would otherwise pass.
    # The wording is deliberately "not in v1's scope" rather than "no
    # longer planned": 0.1.0's published metadata advertised compression,
    # and retiring a public commitment is the maintainer's call, not a
    # documentation PR's. "Never implemented" is the factual half and
    # stays.
    it "states plainly that compression is not in v1" do
      note = readme[/^\[NOTE\]\n====.*?^====$/m]
      expect(note).to be_a(String), "the 0.1.0 correction note is gone"
      expect(note).to match(/compression/i)
      expect(note).to match(/never implemented/)
      expect(note).to match(/not in\s+v1's scope/)
      expect(readme).not_to match(/compression (now |is |will be )?(works|supported|available)/i)
    end

    it "names no capability that was dropped, outside that note" do
      body = readme.sub(/^\[NOTE\]\n====.*?^====$/m, "")
      expect(body).not_to match(/compress/i)
      expect(body).not_to match(/placeholder/i)
      expect(body).not_to match(/Claricle::Validator/)
    end

    # The org moved from `ribose` to `claricle` and these links did not,
    # so every one of them 404'd. Scanned rather than counted, because the
    # wrong org is only visible next to the right one.
    #
    # Both link shapes, not just `github.com`: the License badge reads
    # `img.shields.io/github/license/OWNER/claricle`, so a version keyed
    # to the host missed it entirely -- measured, reverting that one badge
    # to `ribose` left this example green. Matching the owner loosely
    # instead was worse: `lib/claricle/` in the architecture tree and the
    # ownerless `shields.io/gem/v/claricle` badge both scanned as owners.
    it "links to a repository that exists" do
      owners = readme.scan(%r{(?:github\.com|shields\.io/github/\w+)/([\w.-]+)/claricle})
      expect(owners.flatten.uniq).to eq(["claricle"])
    end

    it "names only constants that exist" do
      readme.scan(/Claricle::[A-Z][\w:]*/).uniq.each do |const|
        expect { Object.const_get(const) }.not_to raise_error, "README names #{const}"
      end
    end
  end

  # Grouped by what they are about -- the surface -- rather than by
  # where the claim lives. The first of these reads no README at all.
  describe "the public surface" do
    # Only what the surface tree below cannot reach. That tree is exact on
    # every public namespace, so it already proves `Detector`, `Registry`
    # and `Handlers` are not public constants, and that `Models` exposes
    # no `Base` -- measured, `Claricle.constants` equals
    # `Claricle.constants(false)` and the same holds for `Models`.
    # `Handlers::Base` is the one case left: the walk stops at `Handlers`
    # because it is private, so nothing else looks inside it.
    it "keeps the internals of a private namespace private too" do
      expect(Claricle.const_get(:Handlers).constants).not_to include(:Base)
    end

    # A list of one namespace's constants says nothing about what is
    # nested below it. That is how `FreeFormHash` once reached the public
    # surface without the README naming it, and how `PARSE_STATUSES`,
    # `SEVERITIES` and `POSITIONS` sat public and undocumented after it:
    # privatising all three left every other example in this suite green,
    # so nothing was watching them. Walking the tree closes it for good --
    # a constant added anywhere under `Claricle`, at any depth, has to be
    # accounted for here.
    #
    # `constants(false)`, both halves deliberate. `constants` omits a private
    # constant, which is the question being asked, where `const_get` walks
    # straight past `private_constant` and hands the value back. And
    # `false`, because these are mostly classes: inherited would drag in
    # every constant on `StandardError` and `Thor` and answer a different
    # question.
    #
    # A constant pointing back up would recurse to `SystemStackError`,
    # which fails this example rather than hiding in it. Nothing under
    # `Claricle` does today.
    # The absorbed EMF <-> SVG and PostScript <-> SVG transformer namespaces
    # are public entry points of their own; their internal constant trees
    # belong to the absorbed code and are not enumerated here.
    def surface_of(namespace)
      namespace.constants(false).sort.each_with_object({}) do |name, tree|
        value = namespace.const_get(name)
        tree[name] = if namespace == Claricle && %i[Emfsvg Postsvg Asciidoctor].include?(name)
                       nil
                     elsif value.is_a?(Module)
                       surface_of(value)
                     end
      end
    end

    it "leaves exactly the documented public surface, at every depth" do
      # Claricle::Asciidoctor is opt-in: it exists only after
      # require "claricle/asciidoctor" with Asciidoctor loaded, so the
      # default surface records it only when that file was loaded.
      expected = {
        Backends: { Emf: {}, Eps: {}, Image: {}, Postscript: {}, Ps: {}, Svg: {} },
        BatchResult: {},
        Cgmpdf: { Error: {}, Result: {}, Warning: {} },
        Cli: { Runner: { Status: {} } },
        ConformanceUnavailable: {},
        Context: { PerRactor: {} },
        ConversionError: {},
        DecodeError: {},
        Emfsvg: nil,
        Error: {},
        Image: {},
        ImageResize: { BORDER_WIDTH: nil },
        InvalidFormatError: {},
        InvocationError: {},
        Models: {
          BatchError: {},
          BatchItem: {},
          Conversion: { LOSSINESS_LEVELS: nil },
          FormatCapability: {},
          Inspection: { PARSE_STATUSES: nil },
          Issue: { SEVERITIES: nil },
          Location: {},
          RepairFix: {},
          RepairResult: {},
          Report: {}
        },
        Native: {
          CallError: {},
          FORMAT_CODES: nil,
          NativeError: {},
          STATUS_DECODE: nil,
          STATUS_INVALID_ARGUMENT: nil,
          STATUS_OK: nil,
          STATUS_PROJECTION: nil,
          STATUS_SERIALIZE: nil,
          STATUS_UNSUPPORTED: nil
        },
        Postsvg: nil,
        ProjectionError: {},
        Publish: { INPUTS: nil, PNG_PROFILE: nil, SVG_PROFILE: nil, TARGETS: nil },
        Receipt: { Verification: {} },
        UnknownFormat: {},
        UnsupportedFormat: {},
        UnsupportedProfile: {},
        VERSION: nil
      }
      expected[:Asciidoctor] = nil if Claricle.const_defined?(:Asciidoctor, false)
      expect(surface_of(Claricle)).to eq(expected)
      # Set equality, not order: `methods(false)` answers in definition
      # order, and pinning that would fail on a reshuffle that changes
      # nothing a caller can see. Exactness is what matters, and
      # contain_exactly keeps it.
      expect(Claricle.methods(false))
        .to contain_exactly(:conform?, :conformance_batch, :conformance_report, :context,
                            :convert, :convert_batch, :detect, :formats, :image_resize, :repair)
    end

    # The tree above is what the code exposes; this is what the README
    # says about it. Both halves are needed -- the tree alone lets the
    # README fall silent on a constant, and the README alone lets one
    # appear that it never mentions.
    #
    # `FreeFormHash` and `Validation` are private: the first is a
    # documented workaround for one lutaml-model version, the second a
    # mixin only the already-private `Base` uses. `POSITIONS` joins them
    # because only the private `validate_types` reads it, where the two
    # enums above are vocabulary a caller builds a model from. Publishing
    # any of the three would bind the gem until a major bump.
    it "documents every constant on that surface, and calls the rest private" do
      # Both sentences whole, not the names in them. Naming alone pinned
      # nothing in either direction -- measured twice: with only `include`
      # calls, rewriting "The public surface is" to "Nothing here is
      # public, least of all" stayed green, and before the private
      # sentence was pinned, reversing it to "are public constants" did
      # the same.
      claims("The public surface is `Claricle.detect`, `Claricle.conform?`, " \
             "`Claricle.conformance_report`, `Claricle.conformance_batch`, " \
             "`Claricle.convert`, `Claricle.convert_batch`, `Claricle.repair`, " \
             "`Claricle.image_resize`, " \
             "`Claricle.context`, `Claricle.formats`, " \
             "`Claricle::Context`, `Claricle::Image`, " \
             "`Claricle::Publish` (the Vectory-compatible figure publisher), " \
             "`Claricle::ImageResize` (aliasing `Eikogram::Svg::ImageResize`), " \
             "`Claricle::BatchResult`, " \
             "`Claricle::Receipt` (with its `Receipt::Verification` result), " \
             "`Claricle::Cli` (including `Cli::Runner` and " \
             "`Runner::Status`), `Claricle::Backends` (the conversion glue), " \
             "the absorbed transformer namespaces `Claricle::Emfsvg` and " \
             "`Claricle::Postsvg`, " \
             "the CGM converter `Claricle::Cgmpdf` (`Cgmpdf.to_pdf`, `Cgmpdf::Result` " \
             "and `Cgmpdf::Warning`; the rest of `Cgmpdf` is private), " \
             "`Claricle::VERSION`, `Claricle::Native` (the optional native hub " \
             "conversion lane), the error classes, " \
             "the model classes `Models::BatchError`, `Models::BatchItem`, " \
             "`Models::FormatCapability`, `Models::Inspection`, `Models::Issue`, " \
             "`Models::Location`, `Models::RepairFix`, `Models::RepairResult` and " \
             "`Models::Report`, and the two " \
             "vocabularies those models validate against, " \
             "`Inspection::PARSE_STATUSES` and `Issue::SEVERITIES`.")
      claims("`Detector`, `Registry`, `Batch`, `Fault`, `Handlers::Base`, " \
             "`Models::Base`, " \
             "`Models::FreeFormHash`, `Models::UncoercedInteger`, " \
             "`Models::Validation`, " \
             "`Models::Location::POSITIONS`, `Models::BatchItem::CODES`, " \
             "`Cli::Runner::Status::RANGE`, " \
             "`UnsupportedFormat::ABSENT`, `PngOptions`, `PngRender` and " \
             "`SvgRepair` are private constants.")
      # `::`, not `const_get` -- measured: `Module#const_get` walks
      # straight past `private_constant` and hands the class back, so an
      # assertion written that way passes whatever the visibility is.
      claims("The model class `Models::Conversion` and its vocabulary " \
             "`Conversion::LOSSINESS_LEVELS` are public.")
      claims("`Lossiness` and `Models::BinaryContent` are private constants.")
      expect { Claricle::Lossiness }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Models::BinaryContent }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Models::FreeFormHash }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Models::Validation }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Models::UncoercedInteger }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Models::Location::POSITIONS }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Models::BatchItem::CODES }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::Batch }.to raise_error(NameError, /private constant/)
      expect { Claricle::Fault }.to raise_error(NameError, /private constant/)
      expect { Claricle::Cli::Runner::Status::RANGE }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::UnsupportedFormat::ABSENT }
        .to raise_error(NameError, /private constant/)
      expect { Claricle::PngOptions }.to raise_error(NameError, /private constant/)
      expect { Claricle::PngRender }.to raise_error(NameError, /private constant/)
    end
  end
  # The built spec, not the raw file: a comment mentioning compression is
  # harmless and should not fail this.
  describe "what the gemspec claims" do
    spec = Gem::Specification.load(File.join(root, "claricle.gemspec"))
    prose = "#{spec.summary} #{spec.description}"

    it "ships the text for its declared license" do
      license = File.read(File.join(root, "LICENSE"))

      expect(spec.license).to eq("BSD-2-Clause")
      expect(spec.files).to include("LICENSE")
      expect(license).to include("BSD 2-Clause License", "Copyright (c) 2026, Ribose Inc.")
    end

    it "promises no capability the code lacks" do
      expect(prose).not_to match(/compress/i)
      expect(prose).not_to match(/comprehensive/i)
    end

    # Thor 1.0 and 1.1 reference DidYouMean::SPELL_CHECKERS, which is
    # absent on supported Ruby 3.4. Thor 1.2.0 is the first tested
    # compatible line there; the upper bound keeps unreviewed 2.x out.
    it "requires the supported Thor line" do
      dependency = spec.runtime_dependencies.find { |item| item.name == "thor" }

      expect(dependency.requirement).not_to be_satisfied_by(Gem::Version.new("1.1.0"))
      expect(dependency.requirement).to be_satisfied_by(Gem::Version.new("1.2.0"))
      expect(dependency.requirement).not_to be_satisfied_by(Gem::Version.new("2.0.0"))
    end

    it "no longer depends on the absorbed transformer gems" do
      names = spec.runtime_dependencies.map(&:name)

      expect(names).not_to include("eikogram-emfsvg", "eikogram-postsvg")
      expect(names).to include("eikogram-svg")
    end

    # Published metadata, so a wrong URL here is what a user lands on from
    # the gem page rather than something they can correct in a checkout.
    #
    # Every value, not three named keys: a `bug_tracker_uri` added later
    # would have escaped a list that had to be remembered. Measured
    # against the built spec -- `metadata` is a plain Hash of Strings, and
    # the grep drops the one non-URL value (`rubygems_mfa_required`).
    # `start_with`, so a deeper path like `/issues` stays legal while a
    # wrong owner still fails.
    it "points every public URL at a repository that exists" do
      urls = [spec.homepage, *spec.metadata.values].grep(/github\.com/)
      expect(urls).not_to be_empty
      expect(urls).to all(start_with("https://github.com/claricle/claricle"))
    end

    it "links changelog metadata to the release history" do
      expect(spec.metadata["changelog_uri"])
        .to eq("https://github.com/claricle/claricle/releases")
    end

    # Any bare uppercase token, so an added BMP or AVIF fails rather than
    # going unnoticed by a fixed alternation.
    it "names every format detection supports, and no others" do
      allowed = %w[CGM EMF EPS PDF PNG PS SVG WMF]
      tokens = prose.scan(/\b[A-Z]{2,5}\b/).uniq
      expect(tokens.sort).to eq(allowed.sort)
    end
  end

  describe "the continuous integration workflow" do
    let(:workflow) do
      YAML.safe_load_file(File.join(root, ".github/workflows/main.yml"), aliases: true)
    end

    it "uses a stable runner and current checkout runtime with read-only access" do
      build = workflow.fetch("jobs").fetch("build")

      expect(workflow.fetch("permissions")).to eq("contents" => "read")
      expect(build.fetch("runs-on")).to eq("ubuntu-24.04")
      expect(build.fetch("steps").first.fetch("uses")).to eq("actions/checkout@v6")
    end
  end
end
