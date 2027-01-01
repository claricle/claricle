# frozen_string_literal: true

require "English"
require "fileutils"
require "stringio"
require "tmpdir"
require_relative "../support/pdf_builder"
require_relative "../support/extra_handler_cli"

RSpec.describe Claricle::Cli::Runner do
  include ExtraHandlerCli

  status = described_class::Status
  boom_handler = File.join(__dir__, "..", "fixtures", "faulting_handler", "boom.rb")

  # A real Thor subclass, not a double: the runner's whole job is what
  # happens to an exception on its way out of Thor. Status is captured in
  # a closure because stubbing Claricle::Cli replaces the namespace the
  # probe would otherwise look it up through.
  accepted_arguments = []
  disguised_error = Class.new(StandardError) do
    def class = nil
    def is_a?(_kind) = raise("do not ask the exception to classify itself")
  end
  errors = {
    "enoent" => [Errno::ENOENT, "nope"],
    "invocation" => [Claricle::InvocationError, "bad flags"],
    "unknown" => [Claricle::UnknownFormat, "no signature"],
    "unsupported" => [Claricle::UnsupportedFormat.new(:wmf, :convert)],
    "conversion" => [Claricle::ConversionError, "failed"],
    "standard" => [StandardError, "plain"],
    "argument" => [ArgumentError, "bad arg"],
    "load" => [LoadError, "missing gem"],
    "syntax" => [SyntaxError, "bad syntax"],
    "stack" => [SystemStackError, "too deep"],
    "unknown_utf16" => [Claricle::UnknownFormat, "no signature".encode(Encoding::UTF_16LE)],
    "standard_utf16" => [StandardError, "delegate failure".encode(Encoding::UTF_16LE)],
    "standard_utf7" => [StandardError, "converter missing".dup.force_encoding(Encoding.find("UTF-7"))],
    "standard_invalid_utf8" => [StandardError, "invalid \xFF".b.force_encoding(Encoding::UTF_8)],
    "standard_binary" => [StandardError, "binary \xFF".b],
    "interrupt" => [Interrupt]
  }.freeze

  probe = Class.new(Thor) do
    def self.exit_on_failure? = true

    desc "ok", "succeeds"
    def ok = :not_a_status

    desc "with_status CODE", "returns an explicit status"
    define_method(:with_status) { |code| status.new(code.to_i) }

    desc "integer", "returns a bare integer"
    def integer = 37

    desc "accept VALUE", "accepts a positional value"
    define_method(:accept) { |value| accepted_arguments << value }

    desc "boom CLASS", "raises the named error"
    define_method(:boom) { |name| raise(*errors.fetch(name)) }

    desc "broken_pipe", "fails while writing its own data"
    def broken_pipe
      reader, writer = IO.pipe
      reader.close
      writer.write("unread")
    ensure
      writer&.close
    end

    desc "quit CODE", "exits deliberately"
    def quit(code) = exit(code.to_i)
  end

  run = lambda do |argv|
    described_class.run(argv, output: StringIO.new)
  end

  describe "success" do
    before { stub_const("Claricle::Cli", probe) }

    it "returns 0 when nothing is raised" do
      expect(run.call(["ok"])).to eq(0)
    end

    it "returns an explicitly requested status" do
      expect(run.call(%w[with_status 1])).to eq(1)
    end

    # thor passes a command's return value straight through, so an
    # incidental File.write must not become the exit status.
    it "ignores a bare Integer return" do
      expect(run.call(["integer"])).to eq(0)
    end

    it "preserves valid ASCII-compatible positional text" do
      argument = "é".encode(Encoding.find("Big5-HKSCS"))
      accepted_arguments.clear

      expect(run.call(["accept", argument])).to eq(0)
      expect(accepted_arguments.first.encoding).to eq(argument.encoding)
      expect(accepted_arguments.first.bytes).to eq(argument.bytes)
    end
  end

  describe "Status" do
    it "accepts both ends of the byte range" do
      expect(status.new(0).code).to eq(0)
      expect(status.new(255).code).to eq(255)
    end

    it "refuses a code outside a byte" do
      expect { status.new(256) }.to raise_error(ArgumentError, /0\.\.255/)
      expect { status.new(-1) }.to raise_error(ArgumentError, /0\.\.255/)
    end

    it "refuses a non-Integer" do
      expect { status.new("1") }.to raise_error(ArgumentError, /Integer/)
    end

    it "is frozen" do
      expect(status.new(0)).to be_frozen
    end
  end

  # Everything above drives a probe, so none of it would notice the real
  # CLI losing its commands or its runner wiring.
  describe "the real CLI" do
    def with_closed_stdout
      reader, writer = IO.pipe
      reader.close
      previous_stdout = $stdout
      $stdout = writer
      yield
    ensure
      $stdout = previous_stdout
      writer&.close
    end

    it "returns 0 for version and prints it" do
      expect { expect(described_class.run(["version"])).to eq(0) }
        .to output("Claricle version #{Claricle::VERSION}\n").to_stdout
    end

    {
      # The command inventory is pinned by its own example. This one is
      # about `--` reaching general help at all, so it asserts the SHAPE
      # -- a well-formed Commands block -- and lets the inventory grow as
      # handlers land. Pinning both here made adding a command look like
      # a terminator regression.
      ["--"] => /\ACommands:\n(?:\s+\S+ .+\n)+\n\z/,
      %w[-- version] => /\AUsage:\n\s+\S+ version\n\nDisplay Claricle version\n\z/,
      %w[-- --help] => /\AUsage:\n\s+\S+ help \[COMMAND\]\n\nDescribe available commands or one specific command\n\z/
    }.each do |arguments, expected_output|
      it "preserves #{arguments.inspect} as option-terminator input" do
        expect do
          expect(described_class.run(arguments, output: StringIO.new)).to eq(0)
        end.to output(expected_output).to_stdout

        expect { Claricle::Cli.start(arguments) }.to output(expected_output).to_stdout
      end
    end

    it "returns 2 for an unknown command" do
      expect(described_class.run(["nope"], output: StringIO.new)).to eq(2)
    end

    it "returns 2 for malformed argv text" do
      argument = "\xC3".b.force_encoding(Encoding::UTF_8)

      expect(described_class.run([argument], output: StringIO.new)).to eq(2)
    end

    it "returns 2 for non-ASCII-compatible argv text" do
      argument = "version".encode(Encoding::UTF_16LE)

      expect(described_class.run([argument], output: StringIO.new)).to eq(2)
    end

    it "returns 2 for a non-String argv element" do
      expect(described_class.run([nil], output: StringIO.new)).to eq(2)
    end

    it "returns 2 for a command name in another compatible encoding" do
      argument = "é".encode(Encoding.find("Big5-HKSCS"))

      expect(described_class.run([argument], output: StringIO.new)).to eq(2)
    end

    it "returns 2 when the command name cannot be transcoded" do
      stream = StringIO.new

      expect(described_class.run(["\xFF".b], output: stream)).to eq(2)
      expect(stream.string).to eq("claricle: command name cannot be converted to UTF-8\n")
    end

    it "returns 2 for an encoded abbreviated help target" do
      argument = "é".encode(Encoding.find("Big5-HKSCS"))

      expect(described_class.run(["h", argument], output: StringIO.new)).to eq(2)
    end

    it "returns 2 for an encoded help target after the option terminator" do
      argument = "é".encode(Encoding.find("Big5-HKSCS"))

      expect(described_class.run(["--", argument], output: StringIO.new)).to eq(2)
    end

    {
      "help" => ["help"],
      "version" => ["version"],
      "formats" => ["formats"],
      "inspect" => [
        "inspect", File.join(__dir__, "..", "fixtures", "inspect", "valid.png")
      ]
    }.each do |command, arguments|
      it "returns 0 when #{command} output is closed" do
        result = with_closed_stdout do
          described_class.run(arguments, output: StringIO.new)
        end

        expect(result).to eq(0)
      end
    end

    it "maps an inspect operation's broken pipe to 4" do
      allow(Claricle::Image).to receive(:from_path).and_raise(Errno::EPIPE)

      expect(described_class.run(%w[inspect image.png], output: StringIO.new)).to eq(4)
    end

    # A real handler (spec/fixtures/faulting_handler/boom.rb) whose
    # `inspection` raises the broken pipe, reached through the real
    # executable.
    it "maps inspection generation's broken pipe to 4" do
      _, stderr, code = claricle_with_handler(boom_handler, %w[inspect a.boom],
                                              files: { "a.boom" => "BOOM epipe\n" })

      expect(code).to eq(4)
      expect(stderr).to end_with("claricle: Errno::EPIPE: Broken pipe\n")
    end

    # Nothing a file can contain makes the presenter itself fail, so the
    # fault is injected at that one seam; the image and inspection are real.
    it "maps inspection rendering's broken pipe to 4" do
      valid_png = File.join(__dir__, "..", "fixtures", "inspect", "valid.png")
      inspection = Claricle::Image.from_path(valid_png).inspection
      presenter = Claricle.const_get(:Cli).const_get(:Presenter)
      allow(presenter).to receive(:inspection).with(inspection).and_raise(Errno::EPIPE)

      expect(described_class.run(["inspect", valid_png], output: StringIO.new)).to eq(4)
    end

    it "maps inspection JSON generation's broken pipe to 4" do
      _, stderr, code = claricle_with_handler(boom_handler, %w[inspect a.boom --json],
                                              files: { "a.boom" => "BOOM json_epipe\n" })

      expect(code).to eq(4)
      expect(stderr).to end_with("claricle: Errno::EPIPE: Broken pipe\n")
    end

    it "maps a formats operation's broken pipe to 4" do
      allow(Claricle.const_get(:Registry)).to receive(:formats).and_raise(Errno::EPIPE)

      expect(described_class.run(["formats"], output: StringIO.new)).to eq(4)
    end

    it "maps capability lookup's broken pipe to 4" do
      registry = Claricle.const_get(:Registry)
      allow(registry).to receive(:formats).and_return([:png])
      allow(registry).to receive(:capabilities_for).and_raise(Errno::EPIPE)

      expect(described_class.run(["formats"], output: StringIO.new)).to eq(4)
    end

    it "maps formats rendering's broken pipe to 4" do
      registry = Claricle.const_get(:Registry)
      presenter = Claricle.const_get(:Cli).const_get(:Presenter)
      allow(registry).to receive(:formats).and_return([])
      allow(presenter).to receive(:format_table).with([]).and_raise(Errno::EPIPE)

      expect(described_class.run(["formats"], output: StringIO.new)).to eq(4)
    end

    it "maps formats JSON generation's broken pipe to 4" do
      registry = Claricle.const_get(:Registry)
      allow(registry).to receive(:formats).and_return([])
      allow(Claricle::Models::FormatCapability).to receive(:to_json).with([]).and_raise(Errno::EPIPE)

      expect(described_class.run(%w[formats --json], output: StringIO.new)).to eq(4)
    end

    it "does not hide a non-output error from help" do
      expect(described_class.run(%w[help nope], output: StringIO.new)).to eq(2)
    end

    it "does not consume the caller's argv array" do
      arguments = ["nope"]

      described_class.run(arguments, output: StringIO.new)

      expect(arguments).to eq(["nope"])
    end

    # Pin Thor-contributed commands alongside Claricle's own, so a new
    # inherited command cannot slip into the public inventory.
    it "exposes exactly the intended commands" do
      expect(Claricle::Cli.all_commands.keys)
        .to contain_exactly("conform", "convert", "formats", "help", "inspect", "publish",
                            "repair", "verify-receipt", "version")
    end
  end

  # Thor registers a command under its METHOD name, and `map` only adds
  # an alias -- so `inspect_file` stayed callable, and Thor translates
  # dashes to underscores, so `inspect-file` did too. Three spellings for
  # one documented command.
  describe "the inspect command's spelling" do
    it "answers to the documented name" do
      expect { described_class.run(["inspect", File.join(__dir__, "..", "fixtures", "inspect", "valid.png")]) }
        .to output(/format: png/).to_stdout
    end

    %w[inspect_file inspect-file].each do |spelling|
      it "does not answer to #{spelling}" do
        expect { expect(described_class.run([spelling, "x.png"])).to eq(2) }
          .to output(/Could not find command/).to_stderr
      end
    end

    # described_class here is the Runner, not the Thor class.
    it "lists only the documented command" do
      names = Claricle.const_get(:Cli).all_commands.keys

      expect(names).to include("inspect")
      expect(names).not_to include("inspect_file")
    end

    # The reason the method is not simply `def inspect(file)`. Every
    # example above would pass a CLI that shadowed Object#inspect; only
    # this one would go red, and it goes red loudly -- `p cli` raises
    # ArgumentError.
    it "leaves Object#inspect alone" do
      expect(Claricle.const_get(:Cli).new.inspect).to start_with("#<Claricle::Cli")
    end

    # Thor names a command by its METHOD name in an arity error, so this
    # answered `"claricle inspect_file" was called with no arguments` --
    # the one spelling the examples above prove the CLI rejects. Thor
    # builds the prefix from $0, which is `rspec` here, so the assertion
    # is on the command name rather than the whole line.
    it "names the documented command when no file is given" do
      stream = StringIO.new
      expect(described_class.run(["inspect"], output: stream)).to eq(2)

      expect(stream.string).to match(/ inspect" was called with no arguments/)
      expect(stream.string).not_to include("inspect_file")
    end

    # The rename is keyed off Claricle's own command registry, so Thor's
    # built-ins have to fall through it untouched. `help` is the one that
    # would notice, since it is the only built-in taking an argument.
    it "leaves a Thor built-in's arity error alone" do
      stream = StringIO.new
      described_class.run(%w[help a b c], output: stream)

      expect(stream.string).to match(/ help" was called with arguments/)
    end

    # The copy is what gets renamed. Renaming the registered command
    # instead would break dispatch on the very next call.
    it "does not rename the registered command" do
      described_class.run(["inspect"], output: StringIO.new)

      expect(Claricle.const_get(:Cli).all_commands["inspect"].name).to eq("inspect_file")
    end
  end

  describe "inspect" do
    let(:png) { File.join(__dir__, "..", "fixtures", "inspect", "valid.png") }

    it "prints the metadata and returns 0" do
      expect { expect(described_class.run(["inspect", png])).to eq(0) }
        .to output(/format: png.*dimensions: 4\.0x3\.0.*parse status: ok/m).to_stdout
    end

    # End to end through detection, since an EPS is detected rather than
    # declared here -- the handler specs all pass the format explicitly.
    it "inspects an EPS through the real detector" do
      eps = File.join(__dir__, "..", "fixtures", "inspect", "basic.eps")

      expect { expect(described_class.run(["inspect", eps])).to eq(0) }
        .to output(/format: eps.*dimensions: 100\.0x50\.0.*parse status: ok/m)
        .to_stdout
    end

    # And a PDF, for the same reason -- the handler specs pass :pdf
    # explicitly, so nothing else drives the detector's bare `%PDF-`
    # signature through to a rendered row. Generated into the builder's
    # own temporary directory rather than committed -- the same reason
    # the SVG cases below use a Tempfile: no PDF byte is checked into
    # this repo.
    it "inspects a PDF through the real detector" do
      pdf = PdfBuilder.path(name: "cli")

      expect { expect(described_class.run(["inspect", pdf])).to eq(0) }
        .to output(/format: pdf.*meta\.pages: 1.*meta\.version: 1\.4.*parse status: ok/m)
        .to_stdout
    end

    # The fields a PNG inspection can fill, or dropping one from the
    # renderer leaves the assertions above green. The single-axis rows
    # are the presenter's other branch and no PNG reaches them, so both
    # of them -- width-only AND height-only -- are covered against the
    # presenter directly, further down.
    it "prints dpi, colour space and the meta fields" do
      phys = File.join(__dir__, "..", "fixtures", "inspect", "phys.png")

      expect { described_class.run(["inspect", phys]) }
        .to output(/dpi: 72\.009/).to_stdout
      expect { described_class.run(["inspect", phys]) }
        .to output(/color space: truecolor\+alpha/).to_stdout
      expect { described_class.run(["inspect", phys]) }
        .to output(/meta\.bit_depth: 8.*meta\.compression: 0.*meta\.filter: 0.*meta\.interlace: 0/m)
        .to_stdout
    end

    it "prints an issue's severity and message when one is reported" do
      failed = File.join(__dir__, "..", "fixtures", "inspect", "signature_only.png")

      expect { described_class.run(["inspect", failed]) }
        .to output(/error: PNG header \(IHDR\) could not be read/).to_stdout
    end

    # Empty collections have to survive serialization, or a consumer
    # cannot tell "no issues" from "field absent".
    it "keeps an empty issues array under --json" do
      expect { described_class.run(["inspect", png, "--json"]) }
        .to output(/"issues":\[\]/).to_stdout
    end

    it "reports a file that does not parse, and still exits 0" do
      failed = File.join(__dir__, "..", "fixtures", "inspect", "signature_only.png")

      expect { expect(described_class.run(["inspect", failed])).to eq(0) }
        .to output(/parse status: failed/).to_stdout
    end

    # The plan requires an SVG example end to end, not just PNG. One
    # example, not two: an exit code on its own says nothing about what
    # was printed, and a separate status-only example passed with the
    # unit conversion forced to nil.
    it "prints SVG dimensions and the declared units, and exits 0" do
      Tempfile.create(["logo", ".svg"]) do |file|
        file.write(%(<svg xmlns="http://www.w3.org/2000/svg" width="10mm" height="5mm"/>))
        file.flush

        # Both axes, and enough digits that a wrong conversion cannot
        # hide behind a truncated match.
        expect { expect(described_class.run(["inspect", file.path])).to eq(0) }
          .to output(/format: svg/).to_stdout
        expect { described_class.run(["inspect", file.path]) }
          .to output(/dimensions: 37\.79527559055118\d*x18\.89763779527559\d*/).to_stdout
        expect { described_class.run(["inspect", file.path]) }
          .to output(/^meta\.height: 5mm$/).to_stdout
        expect { described_class.run(["inspect", file.path]) }
          .to output(/^meta\.width: 10mm$/).to_stdout
      end
    end

    # SVG is the first format whose metadata is free text out of the
    # file, and `&#xA;` is a character reference, so XML keeps it as a
    # real newline. Printed raw it made a line of Claricle's own shape.
    #
    # Six characters, because C0 is not the whole set and each forges
    # differently: LF adds a line, CR overwrites the one already there,
    # NEL is C1's own next-line, CSI introduces control sequences, and
    # U+2028/U+2029 are Unicode's line and paragraph separators. All six
    # measured arriving intact before this.
    { "a newline" => ["&#xA;", '\x0A'],
      "a carriage return" => ["&#xD;", '\x0D'],
      "a next-line control" => ["&#x85;", '\x85'],
      "a control sequence introducer" => ["&#x9B;", '\x9B'],
      "a line separator" => ["&#x2028;", '\u{2028}'],
      "a paragraph separator" => ["&#x2029;", '\u{2029}'] }
      .each do |label, (reference, escaped)|
      it "refuses to print #{label} out of a file's metadata" do
        Tempfile.create(["forge", ".svg"]) do |file|
          file.write(%(<svg xmlns="http://www.w3.org/2000/svg" id="a#{reference}error: forged"/>))
          file.flush

          expect { described_class.run(["inspect", file.path]) }
            .to output(/^meta\.id: a#{Regexp.escape(escaped)}error: forged$/).to_stdout
        end
      end
    end

    # Escaping the characters is not enough on its own: a root attribute
    # can simply be NAMED like one of Claricle's own rows. Unprefixed,
    # `error="forged"` printed a line shaped exactly like an issue and
    # `format="png"` printed a second format line contradicting the
    # first.
    it "keeps a file's metadata keys out of its own row labels" do
      Tempfile.create(["forge", ".svg"]) do |file|
        file.write(%(<svg xmlns="http://www.w3.org/2000/svg" error="forged" format="png"/>))
        file.flush

        expect { described_class.run(["inspect", file.path]) }
          .to output(/^meta\.error: forged$/).to_stdout
        expect { described_class.run(["inspect", file.path]) }
          .not_to output(/^error: forged$/).to_stdout
        expect { described_class.run(["inspect", file.path]) }
          .not_to output(/^format: png$/).to_stdout
      end
    end

    # The escaping is presentation, not a change to what was read: the
    # JSON carries the real character, escaped by JSON itself.
    it "keeps the real character under --json" do
      Tempfile.create(["forge", ".svg"]) do |file|
        file.write(%(<svg xmlns="http://www.w3.org/2000/svg" id="a&#xA;b"/>))
        file.flush

        expect { described_class.run(["inspect", file.path, "--json"]) }
          .to output(/"id":"a\\nb"/).to_stdout
      end
    end

    it "exits 2 for a missing file" do
      expect(described_class.run(["inspect", "no/such.png"], output: StringIO.new)).to eq(2)
    end

    # A typo is an ordinary user error, so it reads as a sentence rather
    # than naming Errno::ENOENT at someone who mistyped a filename. Both
    # halves are asserted: `start_with` alone would still pass if the
    # class name were appended rather than prefixed.
    it "does not name the error class for a missing file" do
      stream = StringIO.new
      described_class.run(["inspect", "no/such.png"], output: stream)

      expect(stream.string).to start_with("claricle: No such file or directory")
      expect(stream.string).not_to include("Errno")
    end

    it "escapes control characters in a diagnostic" do
      stream = StringIO.new

      expect(described_class.run(["inspect", "missing\nerror: forged\e[31m"], output: stream)).to eq(2)
      expect(stream.string.lines.size).to eq(1)
      expect(stream.string).to include('missing\\x0Aerror: forged\\x1B[31m')
    end

    it "exits 2 when conform is given a missing file beside a real one" do
      Tempfile.create(["real", ".png"]) do |file|
        stream = StringIO.new

        expect(described_class.run(["conform", file.path, "no/such.png"], output: stream)).to eq(2)
        expect(stream.string).to include("no/such.png")
      end
    end

    it "exits 2 for a directory, naming it as one" do
      Dir.mktmpdir do |dir|
        stream = StringIO.new

        expect(described_class.run(["inspect", dir], output: stream)).to eq(2)
        expect(stream.string).to eq(%(claricle: #{dir.inspect} is a directory, not a file\n))
      end
    end

    it "exits 3 for bytes it cannot identify" do
      Tempfile.create(["junk", ".bin"]) do |file|
        file.write("not an image at all")
        file.flush

        expect(described_class.run(["inspect", file.path], output: StringIO.new)).to eq(3)
      end
    end

    # Detected but unhandled is a different answer from unrecognised, and
    # both are exit 3 -- so assert the message, not just the code. DIB is
    # detected by its handler's probe but has no inspection (it is a
    # convert-only hub format).
    it "exits 3 for a detected format whose handler does not implement inspect" do
      stream = StringIO.new
      dib = File.join(__dir__, "..", "fixtures", "convert", "one_pixel.dib")

      expect(described_class.run(["inspect", dib], output: stream)).to eq(3)
      expect(stream.string).to match(/not supported/)
    end
  end

  # PNG fills both dimensions or neither, so the presenter's one-axis
  # branch is unreachable through any command today. It is written for
  # SVG, which can declare a width and no height, and it is asserted
  # here rather than left to item 03 -- otherwise "7.0x" would be the
  # first anyone hears of it.
  describe "the presenter's dimension rows" do
    let(:presenter) { Claricle.const_get(:Cli).const_get(:Presenter) }

    it "puts both on one line when both are known" do
      inspection = Claricle::Models::Inspection.new(
        format: "svg", width: 7.0, height: 3.0, parse_status: "ok"
      )

      expect(presenter.inspection(inspection)).to include("dimensions: 7.0x3.0")
    end

    it "names the axis it has when only width is known" do
      inspection = Claricle::Models::Inspection.new(
        format: "svg", width: 7.0, parse_status: "ok"
      )
      rendered = presenter.inspection(inspection)

      expect(rendered).to include("width: 7.0")
      expect(rendered).not_to include("height")
      expect(rendered).not_to include("7.0x")
    end

    # The mirror case. Without it, a renderer that drops a known height
    # whenever width is nil stays green, and the comment further up
    # claimed this row was covered when it was not.
    it "names the axis it has when only height is known" do
      inspection = Claricle::Models::Inspection.new(
        format: "svg", height: 3.0, parse_status: "ok"
      )
      rendered = presenter.inspection(inspection)

      expect(rendered).to include("height: 3.0")
      expect(rendered).not_to include("width")
      expect(rendered).not_to include("x3.0")
    end
  end

  describe "formats" do
    it "prints what png can actually do" do
      expect { expect(described_class.run(["formats"])).to eq(0) }
        .to output(/png\tinspect/).to_stdout
    end

    # The command must not advertise an operation a handler has not
    # implemented. Asserting the whole line, because "prints no conform"
    # would also pass if the command printed nothing at all. emf, eps, ps
    # and svg claim inspect, conform and convert; pdf and png claim
    # inspect and conform only (no vectory class to convert through),
    # gaining convert when the native hub lane is loadable and the
    # hub-only formats (dib, qr) appear with convert only. cgm's PDF
    # conversion is the gem's own Ruby converter, so it leads cgm's
    # target list.
    it "claims conform and convert only where a handler implements them" do
      expected =
        if Claricle::Native.available?
          "cgm\tinspect, conform, convert\ndib\tconvert\nemf\tinspect, conform, convert\n" \
            "eps\tinspect, conform, convert\npdf\tinspect, conform, convert\n" \
            "png\tinspect, conform, convert\nps\tinspect, conform, convert\n" \
            "qr\tconvert\nsvg\tinspect, conform, convert, repair\n" \
            "wmf\tinspect, convert\n"
        else
          "cgm\tinspect, conform, convert\nemf\tinspect, conform, convert\neps\tinspect, conform, convert\n" \
            "pdf\tinspect, conform\npng\tinspect, conform\n" \
            "ps\tinspect, conform, convert\nsvg\tinspect, conform, convert, repair\n" \
            "wmf\tinspect\n"
        end
      expect { described_class.run(["formats"]) }.to output(expected).to_stdout
    end

    it "emits a fixed row shape under --json" do
      registry = Claricle.const_get(:Registry)
      wmf_targets = JSON.generate(registry.convert_targets_for(:wmf).map(&:to_s))
      expected =
        if Claricle::Native.available?
          cgm = %({"format":"cgm","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["pdf","svg","png","emf","ps","eps","dib","qr"]})
          dib = %({"format":"dib","inspect":false,"conform":false,"convert":true,"repair":false,) +
                %("convert_to":["png","qr"]})
          emf = %({"format":"emf","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["svg","eps","ps","cgm","pdf","png","dib","qr"]})
          eps = %({"format":"eps","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["svg","emf","ps","cgm","pdf","png","dib","qr"]})
          pdf = %({"format":"pdf","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["svg","emf","cgm","ps","eps","png","dib","qr"]})
          png = %({"format":"png","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["dib","qr"]})
          ps = %({"format":"ps","inspect":true,"conform":true,"convert":true,"repair":false,) +
               %("convert_to":["svg","emf","eps","cgm","pdf","png","dib","qr"]})
          qr = %({"format":"qr","inspect":false,"conform":false,"convert":true,"repair":false,) +
               %("convert_to":["svg","emf","cgm","pdf","ps","eps","png","dib"]})
          svg = %({"format":"svg","inspect":true,"conform":true,"convert":true,"repair":true,) +
                %("convert_to":["eps","ps","emf","cgm","pdf","png","dib","qr"]})
          wmf_prefix = %({"format":"wmf","inspect":true,"conform":false,"convert":true,"repair":false,)
          wmf = %(#{wmf_prefix}"convert_to":#{wmf_targets}})
          "[#{[cgm, dib, emf, eps, pdf, png, ps, qr, svg, wmf].join(",")}]\n"
        else
          cgm = %({"format":"cgm","inspect":true,"conform":true,"convert":true,"repair":false,"convert_to":["pdf"]})
          emf = %({"format":"emf","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["svg","eps","ps"]})
          eps = %({"format":"eps","inspect":true,"conform":true,"convert":true,"repair":false,) +
                %("convert_to":["svg","emf","ps"]})
          pdf = %({"format":"pdf","inspect":true,"conform":true,"convert":false,"repair":false,"convert_to":[]})
          png = %({"format":"png","inspect":true,"conform":true,"convert":false,"repair":false,"convert_to":[]})
          ps = %({"format":"ps","inspect":true,"conform":true,"convert":true,"repair":false,) +
               %("convert_to":["svg","emf","eps"]})
          svg = %({"format":"svg","inspect":true,"conform":true,"convert":true,"repair":true,) +
                %("convert_to":["eps","ps","emf"]})
          wmf = %({"format":"wmf","inspect":true,"conform":false,"convert":false,"repair":false,"convert_to":[]})
          "[#{[cgm, emf, eps, pdf, png, ps, svg, wmf].join(",")}]\n"
        end

      expect { described_class.run(["formats", "--json"]) }.to output(expected).to_stdout
    end
  end

  # Shared by "conform" and "convert" below -- both drive real files
  # through the real CLI and need the same workspace and capture helpers.
  # `fixtures` and `workspace` stay at this outer scope rather than each
  # describe defining its own, since a lambda assigned inside one `describe`
  # is a Ruby-scoped local and is not visible to a sibling block; `def`
  # inside a describe defines an instance method on THAT example group's
  # class, which a sibling does not inherit either.
  fixtures = File.join(__dir__, "..", "fixtures", "inspect")
  convert_fixtures = File.join(__dir__, "..", "fixtures", "convert")

  workspace = lambda do |*names, &block|
    Dir.mktmpdir do |dir|
      names.each { |name, source| FileUtils.cp(File.join(fixtures, source), File.join(dir, name)) }
      Dir.chdir(dir, &block)
    end
  end

  # A parallel workspace for pdf: its fixtures are built on demand by
  # `PdfBuilder`, not sourced from `spec/fixtures/inspect`, so `source`
  # here is already the absolute path `PdfBuilder.path` returns rather
  # than a filename to join against `fixtures`.
  pdf_workspace = lambda do |*names, &block|
    Dir.mktmpdir do |dir|
      names.each { |name, source| FileUtils.cp(source, File.join(dir, name)) }
      Dir.chdir(dir, &block)
    end
  end

  def capture_stdout
    previous = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = previous
  end

  def closed_stdout
    reader, writer = IO.pipe
    reader.close
    previous = $stdout
    $stdout = writer
    yield
  ensure
    $stdout = previous
    writer&.close
  end

  # emf, eps, pdf, png, ps, cgm and svg implement conformance_report now;
  # wmf has no conformance lens, so it carries the exit-3 UnsupportedFormat
  # story on. Exit 0 and 1 arrive end to end through png, svg and ps/eps.
  describe "conform" do
    conform_fixtures = File.join(__dir__, "..", "fixtures", "conform")
    wmf_fixture = File.expand_path("../fixtures/detector/std.wmf", __dir__)

    conform_workspace = lambda do |*names, &block|
      Dir.mktmpdir do |dir|
        names.each { |name, source| FileUtils.cp(File.join(conform_fixtures, source), File.join(dir, name)) }
        Dir.chdir(dir, &block)
      end
    end

    # The two ends of the scale, on a PAIR of SVG files that differ by one
    # attribute. A run that reported everything conformant, or everything
    # broken, passes one of these and fails the other.
    it "exits 0 for a conformant SVG file" do
      conform_workspace.call(["a.svg", "valid.svg"]) do
        expect(described_class.run(%w[conform a.svg], output: StringIO.new)).to eq(0)
      end
    end

    it "exits 1 for a nonconformant SVG file, and names the requirement" do
      conform_workspace.call(["a.svg", "no_viewbox.svg"]) do
        printed = capture_stdout do
          expect(described_class.run(%w[conform a.svg], output: StringIO.new)).to eq(1)
        end

        expect(printed).to include("viewbox_required")
      end
    end

    # A batch of both, so the exit code is the WORST of the two rather
    # than the first or the last. Reversed order would pass a runner that
    # simply returned the final file's code.
    it "exits with the worst code across a mixed SVG batch" do
      conform_workspace.call(["a.svg", "valid.svg"], ["b.svg", "no_viewbox.svg"]) do
        expect(described_class.run(["conform", "--pattern", "*.svg"], output: StringIO.new)).to eq(1)
      end
    end

    # The failure is collected into an envelope rather than raised, so it
    # reaches the user through the command's own stderr line, not the
    # runner's exception reporting. Both halves: the code AND what it said.
    it "exits 3 for a format nothing conforms, and says which" do
      pdf_workspace.call(["a.wmf", wmf_fixture]) do
        expect(described_class.run(%w[conform a.wmf], output: StringIO.new)).to eq(3)
        expect { described_class.run(%w[conform a.wmf], output: StringIO.new) }
          .to output(/:wmf is not supported/).to_stderr
      end
    end

    # The first real conformance verdicts to reach the CLI end to end:
    # png implements conformance_report now, so 0 and 1 are reachable
    # without a stub.
    it "exits 0 for a conformant PNG, and prints its verdict" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[conform a.png], output: StringIO.new)).to eq(0)
        expect { described_class.run(%w[conform a.png], output: StringIO.new) }
          .to output("a.png: yes\n").to_stdout
      end
    end

    # The specific mapped issue (severity, code, message, location) is
    # pinned in png_spec.rb; this end-to-end check is only that a
    # png.-coded error line reaches stdout for a real nonconformant file.
    it "exits 1 for a nonconformant PNG, with an error line on stdout" do
      workspace.call(["a.png", "short_ihdr.png"]) do
        expect(described_class.run(%w[conform a.png], output: StringIO.new)).to eq(1)
        expect { described_class.run(%w[conform a.png], output: StringIO.new) }
          .to output(/\Aa\.png: no\n {2}error \[png\./).to_stdout
      end
    end

    # Exit 4 is the defect code. A corrupt fixture is nonconformance and
    # exits 1, so the probe is a real handler class (boom.rb, dropped into
    # a scratch lib/) that raises outside every allowlist, run through the
    # real executable.
    it "exits 4 when the handler raises outside its allowlist, and says what" do
      stdout, stderr, code = claricle_with_handler(boom_handler, %w[conform a.boom],
                                                   files: { "a.boom" => "BOOM defect\n" })

      expect([code, stdout]).to eq([4, ""])
      expect(stderr).to end_with("claricle: a.boom: handler defect\n")
    end

    # The first real conformance verdicts to reach the CLI end to end: pdf
    # implements conformance_report now, so 0 and 1 are reachable without a
    # stub.
    it "exits 0 for a conformant PDF, and prints its verdict" do
      pdf_workspace.call(["a.pdf", PdfBuilder.path(name: "cli-valid")]) do
        expect(described_class.run(%w[conform a.pdf], output: StringIO.new)).to eq(0)
        expect { described_class.run(%w[conform a.pdf], output: StringIO.new) }
          .to output("a.pdf: yes\n").to_stdout
      end
    end

    # The specific mapped issue (severity, code, message, location) is
    # pinned in pdf_spec.rb; this end-to-end check is only that the
    # error line for a real nonconformant file reaches stdout with the
    # RIGHT code. Anchored to the full code, not a `PDF_STRUCTURE`
    # prefix match: the handler defines two codes, `PDF_STRUCTURE` (a
    # string `Validator.validate` returned) and
    # `PDF_STRUCTURE_UNREADABLE` (a raise it caught) -- a catalog-less
    # fixture hits the second, and an unanchored prefix match cannot
    # tell the two apart.
    it "exits 1 for a nonconformant PDF, with an error line on stdout" do
      catalog_less = PdfBuilder.path(name: "cli-catalog-less", trailer: "<< /Size 4 >>")
      pdf_workspace.call(["a.pdf", catalog_less]) do
        expect(described_class.run(%w[conform a.pdf], output: StringIO.new)).to eq(1)
        expect { described_class.run(%w[conform a.pdf], output: StringIO.new) }
          .to output(/\Aa\.pdf: no\n {2}error \[PDF_STRUCTURE_UNREADABLE\]/).to_stdout
      end
    end

    # A real EMF whose record chain is cut short: the emf handler's own
    # error code has to reach stdout with exit 1.
    it "exits 1 for a nonconformant EMF, with an error line on stdout" do
      workspace.call(["a.emf", "broken_suffix.emf"]) do
        expect(described_class.run(%w[conform a.emf], output: StringIO.new)).to eq(1)
        expect { described_class.run(%w[conform a.emf], output: StringIO.new) }
          .to output(/\Aa\.emf: no\n {2}error \[emf\.record_framing\]/).to_stdout
      end
    end

    it "exits 2 for a pattern that matched nothing" do
      workspace.call do
        expect(described_class.run(["conform", "--pattern", "none-*.png"], output: StringIO.new))
          .to eq(2)
      end
    end

    # Thor accepts the command with no arguments at all, so the command has
    # to refuse it rather than treating an empty batch as success -- and say
    # what was wrong, rather than reporting an empty list of things that
    # matched nothing.
    it "exits 2 when given neither a file nor a pattern" do
      workspace.call do
        expect(described_class.run(["conform"], output: StringIO.new)).to eq(2)
        expect { described_class.run(["conform"], output: $stderr) }
          .to output("claricle: no files given\n").to_stderr
      end
    end

    # described_92.emf conforms with a warning (verdict "suspicious"):
    # clean enough to pass, not clean enough for --strict. The flag the
    # user typed has to reach the verdict, not a default that silently won.
    it "applies strict only when --strict was given" do
      workspace.call(["a.emf", "described_92.emf"]) do
        expect(described_class.run(%w[conform a.emf], output: StringIO.new)).to eq(0)
        expect(described_class.run(%w[conform a.emf --strict], output: StringIO.new)).to eq(1)
      end
    end

    # Profile and level mistakes are invocation errors. A conformance
    # failure under a recognised profile remains an ordinary exit 1.
    #
    #   a name no format defines        2   a typo in the invocation
    #   a name THIS format lacks        2   the requested pairing is invalid
    #   a name the format defines       0   or 1, on the file's own merits
    #
    # Every one goes through the real Runner, not a stub, because the exit
    # code is the only part of this a user ever sees.
    it "exits 2 for a profile another format defines but this one does not" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[conform a.png --profile base], output: StringIO.new))
          .to eq(2)
        expect { described_class.run(%w[conform a.png --profile base], output: $stderr) }
          .to output(/:png does not define profile "base"; it defines none/).to_stderr
      end
    end

    it "runs a PDF profile at the requested level" do
      pdf_workspace.call(["a.pdf", PdfBuilder.path(name: "profile-cli")]) do
        expect(described_class.run(%w[conform a.pdf --profile pdf_a --level a1b], output: StringIO.new))
          .to eq(1)
      end
    end

    it "exits 2 for an invalid PDF profile level" do
      pdf_workspace.call(["a.pdf", PdfBuilder.path(name: "profile-cli")]) do
        expect(described_class.run(%w[conform a.pdf --profile pdf_a --level nonsense], output: StringIO.new))
          .to eq(2)
      end
    end

    # Real behavior, not a forwarding mock: a profile name no format
    # defines is a bad invocation checked before the batch runs, and it
    # reaches the user through the command's real exit code and message.
    it "exits 2 for a --profile no format defines" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[conform a.png --profile nope], output: StringIO.new))
          .to eq(2)
        expect { described_class.run(%w[conform a.png --profile nope], output: $stderr) }
          .to output(/no format defines a profile named "nope"/).to_stderr
      end
    end

    # A closed consumer must not turn a failure into a success. Every other
    # command can only succeed, so the shared closed-output table asserts 0
    # for them; here 0 would be the bug.
    #
    # `--json`, deliberately. Without it a batch whose every file failed
    # writes nothing at all to stdout -- the verdict lines are empty and the
    # failures go to stderr -- so nothing raises EPIPE and the example would
    # pass whether the status were settled before the write or after it.
    # Measured: the plain form leaves a mutant that returns
    # `tolerate_closed_output`'s own 0 alive. `--json` always writes, so it
    # reaches the arm where the ordering can actually break.
    it "keeps its status when the output is closed" do
      pdf_workspace.call(["a.wmf", wmf_fixture]) do
        json = closed_stdout do
          described_class.run(%w[conform a.wmf --json], output: StringIO.new)
        end
        plain = closed_stdout { described_class.run(%w[conform a.wmf], output: StringIO.new) }

        expect([json, plain]).to eq([3, 3])
      end
    end

    describe "--json" do
      # Shape cannot follow invocation syntax: a filename may legally
      # contain glob characters and a shell expands an unquoted glob before
      # Claricle sees it, so "which form did the user type" is not knowable.
      # One file gets the same array a batch gets.
      it "emits an array for a single file, not a bare object" do
        pdf_workspace.call(["a.wmf", wmf_fixture]) do
          json = nil
          expect { json = described_class.run(%w[conform a.wmf --json], output: StringIO.new) }
            .to output(/\A\[\{/).to_stdout
          expect(json).to eq(3)
        end
      end

      it "carries the whole envelope for a single failure" do
        pdf_workspace.call(["a.wmf", wmf_fixture]) do
          rendered = capture_stdout { described_class.run(%w[conform a.wmf --json]) }
          rows = JSON.parse(rendered)

          expect(rows.length).to eq(1)
          expect(rows.first["path"]).to eq("a.wmf")
          expect(rows.first["status"]).to eq("error")
          expect(rows.first["exit_code"]).to eq(3)
          expect(rows.first["error"]["code"]).to eq("Claricle::UnsupportedFormat")
        end
      end

      # A conformant file's real envelope, contrasted with the failure
      # shape above: `result` carries the Report, `error` stays nil.
      it "carries the whole envelope for a conformant file" do
        workspace.call(["a.png", "valid.png"]) do
          rendered = capture_stdout { described_class.run(%w[conform a.png --json]) }
          rows = JSON.parse(rendered)

          expect(rows.length).to eq(1)
          expect(rows.first["status"]).to eq("ok")
          expect(rows.first["exit_code"]).to eq(0)
          expect(rows.first["error"]).to be_nil
          expect(rows.first["result"]["valid"]).to eq("yes")
        end
      end

      # A conformant file's real envelope, contrasted with the failure
      # shape above: `result` carries the Report, `error` stays nil.
      it "carries the whole envelope for a conformant file" do
        pdf_workspace.call(["a.pdf", PdfBuilder.path(name: "cli-json-valid")]) do
          rendered = capture_stdout { described_class.run(%w[conform a.pdf --json]) }
          rows = JSON.parse(rendered)

          expect(rows.length).to eq(1)
          expect(rows.first["status"]).to eq("ok")
          expect(rows.first["exit_code"]).to eq(0)
          expect(rows.first["error"]).to be_nil
          expect(rows.first["result"]["valid"]).to eq("yes")
        end
      end

      it "emits one element per file, in path order" do
        workspace.call(["a.png", "valid.png"], ["b.eps", "basic.eps"]) do
          rendered = capture_stdout { described_class.run(%w[conform --pattern * --json]) }

          expect(JSON.parse(rendered).map { |row| row["path"] }).to eq(%w[a.png b.eps])
        end
      end
    end

    # One stderr line per failed file, and nothing on stdout for it: stdout
    # carries verdicts, and a file with no verdict has nothing to say there.
    it "reports a failed file on stderr and not on stdout" do
      pdf_workspace.call(["a.wmf", wmf_fixture], ["b.wmf", wmf_fixture]) do
        expect { described_class.run(%w[conform --pattern *.wmf], output: StringIO.new) }
          .to output("").to_stdout
        expect { described_class.run(%w[conform --pattern *.wmf], output: StringIO.new) }
          .to output(/claricle: a\.wmf: .*\nclaricle: b\.wmf: /).to_stderr
      end
    end

    it "stays silent on stderr under --json" do
      workspace.call(["a.png", "valid.png"]) do
        expect { described_class.run(%w[conform a.png --json], output: StringIO.new) }
          .not_to output.to_stderr
      end
    end
  end

  # Most specs here drive png fixtures, and no handler with a png SOURCE
  # implements convert -- so a real conversion of one answers
  # UnsupportedFormat, exit 3. That keeps those examples on the command's
  # own boundary/plumbing: argument validation, --to inference, the
  # whole-batch destination preflight, and --force reaching Writer. The
  # examples that need a successful conversion copy a real svg fixture in
  # and convert it to ps.
  describe "convert" do
    it "detects binary CGM and writes a readable PDF through the registry" do
      source = File.expand_path("../fixtures/cgm/text.cgm", __dir__)
      pdf_workspace.call(["label.cgm", source]) do
        capture_stdout do
          expect(described_class.run(%w[convert label.cgm --output label.pdf], output: StringIO.new)).to eq(0)
        end
        page = Eikogram::Pdf.parse(File.binread("label.pdf")).pages.first
        expect(page.media_box).to eq([0, 0, 200, 100])
        expect(page.decoded_content).to include("Label")
      end
    end

    it "exits 2 when given neither a file nor a pattern" do
      workspace.call do
        expect(described_class.run(["convert"], output: StringIO.new)).to eq(2)
        expect { described_class.run(["convert"], output: $stderr) }
          .to output("claricle: no files given\n").to_stderr
      end
    end

    # The message is asserted, not just the code: an unknown-command error
    # (a missing `convert` command entirely) also answers 2, so the code
    # alone does not distinguish "the command exists and refused this
    # pattern" from "there is no such command".
    it "exits 2 for a pattern that matched nothing" do
      workspace.call do
        expect(described_class.run(["convert", "--pattern", "none-*.png"], output: StringIO.new))
          .to eq(2)
        expect { described_class.run(["convert", "--pattern", "none-*.png"], output: $stderr) }
          .to output(/no files matched "none-\*\.png"/).to_stderr
      end
    end

    it "exits 2 for an unknown --to, naming the value" do
      workspace.call(["a.png", "valid.png"]) do
        stream = StringIO.new

        expect(described_class.run(%w[convert a.png --to bogus], output: stream)).to eq(2)
        expect(stream.string).to eq(%(claricle: unknown format "bogus" for --to\n))
      end
    end

    it "keeps exit 3 for a known but unsupported --to" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --to svg], output: StringIO.new)).to eq(3)
      end
    end

    it "exits 2 for a directory, naming it as one" do
      workspace.call do
        Dir.mkdir("d")
        stream = StringIO.new

        expect(described_class.run(%w[convert d --to eps], output: stream)).to eq(2)
        expect(stream.string).to eq(%(claricle: "d" is a directory, not a file\n))
      end
    end

    it "exits 2 when --output is given and more than one source matches" do
      workspace.call(["a.png", "valid.png"], ["b.png", "valid.png"]) do
        expect(described_class.run(%w[convert --pattern *.png --to svg --output out.svg],
                                   output: StringIO.new)).to eq(2)
        expect do
          described_class.run(%w[convert --pattern *.png --to svg --output out.svg],
                              output: $stderr)
        end
          .to output(/--output takes a single source; 2 files matched/).to_stderr
      end
    end

    it "exits 2 when neither --to nor --output is given" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png], output: StringIO.new)).to eq(2)
        expect { described_class.run(%w[convert a.png], output: $stderr) }
          .to output(/give --to, or an --output with a recognised format extension/).to_stderr
      end
    end

    # An explicit empty `--to ""` is Ruby-truthy, so it used to slip past
    # the "no target" check and build a bogus `:""` target instead --
    # `%w[]` can't spell a literal empty argument, hence the plain array.
    it "exits 2 for an empty --to, the same as no --to at all" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(["convert", "a.png", "--to", ""], output: StringIO.new)).to eq(2)
        expect { described_class.run(["convert", "a.png", "--to", ""], output: $stderr) }
          .to output(/give --to, or an --output with a recognised format extension/).to_stderr
      end
    end

    it "exits 2 for --output - with no --to, since there is no extension to infer from" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --output -], output: StringIO.new)).to eq(2)
        expect { described_class.run(%w[convert a.png --output -], output: $stderr) }
          .to output(/--output - needs --to; there is no extension to infer from/).to_stderr
      end
    end

    it "exits 2 for an --output extension nothing recognises, with no --to" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --output out.bogus], output: StringIO.new))
          .to eq(2)
        expect { described_class.run(%w[convert a.png --output out.bogus], output: $stderr) }
          .to output(/--output "out\.bogus" has no recognised format extension; give --to/).to_stderr
      end
    end

    it "exits 2 when --to and --output's extension name different formats" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --to svg --output result.emf],
                                   output: StringIO.new)).to eq(2)
        expect do
          described_class.run(%w[convert a.png --to svg --output result.emf],
                              output: $stderr)
        end
          .to output(/--to svg conflicts with --output result\.emf \(looks like emf\)/).to_stderr
      end
    end

    # `--to` is not given at all here, so this is the only end-to-end proof
    # that a recognised `--output` extension actually resolves the target:
    # UnsupportedFormat names the target it was asked to convert TO, so a
    # wrong inference would print a different format in this message.
    it "infers --to from a recognised --output extension" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --output out.svg], output: StringIO.new))
          .to eq(3)
        expect { described_class.run(%w[convert a.png --output out.svg], output: $stderr) }
          .to output(/:png is not supported for convert to :svg/).to_stderr
      end
    end

    it "exits 3 for a real conversion attempt, and says which format and target" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --to svg], output: StringIO.new)).to eq(3)
        expect { described_class.run(%w[convert a.png --to svg], output: StringIO.new) }
          .to output(/:png is not supported for convert to :svg/).to_stderr
      end
    end

    # `--to` is case-folded to the registry's own lowercase spelling.
    # Before that fold, `--to SVG` alone (no `--output`, so nothing for it
    # to conflict with) reached the real conversion attempt with the
    # UNFOLDED `:SVG` as the target and printed it uppercase.
    it "treats --to case-insensitively" do
      workspace.call(["a.png", "valid.png"]) do
        expect(described_class.run(%w[convert a.png --to SVG], output: StringIO.new)).to eq(3)
        expect { described_class.run(%w[convert a.png --to SVG], output: StringIO.new) }
          .to output(/:png is not supported for convert to :svg/).to_stderr
      end
    end

    # The sharper case: before the fold, `--to EPS` on an already-EPS
    # source compared `:eps == :EPS`, found them unequal, and skipped the
    # same-format guard entirely -- reaching a real (exit 3) conversion
    # attempt instead of the exit-2 invocation error a same-format `--to`
    # is supposed to be.
    it "matches the source's own format case-insensitively for the same-format guard" do
      workspace.call(["a.eps", "basic.eps"]) do
        expect(described_class.run(%w[convert a.eps --to EPS --output copy.eps],
                                   output: StringIO.new)).to eq(2)
        expect do
          described_class.run(%w[convert a.eps --to EPS --output copy.eps],
                              output: StringIO.new)
        end
          .to output(/a\.eps is already eps; nothing to convert to/).to_stderr
      end
    end

    # `--output` is given explicitly here, and given a DIFFERENT name than
    # the source: with no `--output`, the derived destination for
    # `a.eps --to eps` is `a.eps` itself, which Writer's own
    # would-overwrite-an-input check refuses first (proven separately
    # below) -- so an explicit, distinct `--output` is what actually
    # reaches this check rather than the write-lifecycle one.
    it "exits 2 when --to names the file's own already-detected format" do
      workspace.call(["a.eps", "basic.eps"]) do
        expect(described_class.run(%w[convert a.eps --to eps --output copy.eps],
                                   output: StringIO.new)).to eq(2)
        expect do
          described_class.run(%w[convert a.eps --to eps --output copy.eps],
                              output: StringIO.new)
        end
          .to output(/a\.eps is already eps; nothing to convert to/).to_stderr
      end
    end

    # With no `--output`, `--to` equal to the source's own format derives a
    # destination identical to the source itself. That destination already
    # exists -- it IS the source -- so Writer's own file-exists preflight
    # refuses it before `convert_one`'s dedicated same-format check, or even
    # the overwrite-an-input check behind it, is ever reached. A
    # *different* invocation error, same exit code, and it is the one a
    # bare `--to <own format>` actually hits in practice.
    it "exits 2 for --to naming the source's own format with no --output, via the file-exists check" do
      workspace.call(["a.eps", "basic.eps"]) do
        expect(described_class.run(%w[convert a.eps --to eps], output: StringIO.new)).to eq(2)
        expect { described_class.run(%w[convert a.eps --to eps], output: $stderr) }
          .to output(/output file exists.*a\.eps/).to_stderr
      end
    end

    describe "--force" do
      # The destination collides with a file that already exists, so this
      # is the one end-to-end proof `--force` reaches the write lifecycle
      # at all in this milestone -- without it, no real conversion ever
      # gets far enough to ask Writer anything.
      it "reaches the preflight collision check, not just the CLI flag" do
        workspace.call(["a.png", "valid.png"]) do
          File.write("a.svg", "already here")

          expect(described_class.run(%w[convert a.png --to svg], output: StringIO.new)).to eq(2)
          expect { described_class.run(%w[convert a.png --to svg], output: $stderr) }
            .to output(/output file exists.*a\.svg/).to_stderr

          expect(described_class.run(%w[convert a.png --to svg --force], output: StringIO.new))
            .to eq(3)
          expect { described_class.run(%w[convert a.png --to svg --force], output: StringIO.new) }
            .to output(/:png is not supported for convert to :svg/).to_stderr
        end
      end
    end

    # Two real fixtures whose DERIVED destinations collide -- proves the
    # whole-batch preflight runs before any file's conversion is attempted,
    # not just before the write. If preflight ran per file instead of for
    # the whole set up front, the first file would reach a real (failing)
    # conversion attempt before the second file's collision was ever seen.
    it "refuses the whole batch before any file is converted, on a derived-destination collision" do
      workspace.call(["x.emf", "valid.emf"], ["x.eps", "basic.eps"]) do
        expect(Claricle::Image).not_to receive(:from_path)

        expect(described_class.run(%w[convert --pattern x.* --to svg], output: StringIO.new))
          .to eq(2)
        expect { described_class.run(%w[convert --pattern x.* --to svg], output: $stderr) }
          .to output(/two outputs are the same file.*x\.svg.*x\.svg/).to_stderr
      end
    end

    it "exits 2 for --output - with --json, without reaching Claricle.convert_batch" do
      workspace.call(["a.png", "valid.png"]) do
        expect(Claricle).not_to receive(:convert_batch)

        expect(described_class.run(%w[convert a.png --to svg --output - --json],
                                   output: StringIO.new)).to eq(2)
        expect do
          described_class.run(%w[convert a.png --to svg --output - --json],
                              output: $stderr)
        end
          .to output(/--json is not supported with --output -/).to_stderr
      end
    end

    # 04-convert.md's own explicit ask for this step: "`--output -` spec
    # asserts stdout carries bytes only, with no trailing newline." A real
    # svg -> ps conversion; the expected bytes come from converting the
    # same file through the module API, so any byte the CLI adds or drops
    # on stdout fails this.
    #
    # stderr is NOT expected to stay empty: the plan card also says
    # "everything else -- the human summary, lossiness warnings, error
    # text -- goes to stderr in that mode", and `write_convert` renders
    # that summary, so this asserts the exact line rather than silence.
    # One example, not two: this is a claim about BOTH streams' division
    # of labor, so a stray write on either one should fail it.
    it "writes exactly the converted bytes to stdout, nothing added, and the summary line to stderr" do
      workspace.call do
        FileUtils.cp(File.join(convert_fixtures, "rect_and_line.svg"), "a.svg")
        expected = Claricle::Image.from_path("a.svg").convert(to: :ps).content

        stdout = StringIO.new
        stderr = StringIO.new
        previous_stdout = $stdout
        previous_stderr = $stderr
        $stdout = stdout
        $stderr = stderr
        begin
          described_class.run(%w[convert a.svg --to ps --output -], output: StringIO.new)
        ensure
          $stdout = previous_stdout
          $stderr = previous_stderr
        end

        expect(stdout.string.b).to eq(expected.b)
        expect(stderr.string).to eq("a.svg -> ps: - (lossless)\n")
      end
    end

    # Every other command's closed-stdout behavior is proven in "the real
    # CLI" above (returns 0). `--output -` writes its bytes DURING
    # `Claricle.convert_batch`, inside Batch's own per-file rescue, so a
    # closed pipe there used to surface as an ordinary conversion failure
    # (exit 4) instead of the exit-0 every sibling command gives -- the
    # `tolerate_closed_output` wrapper around `write_convert` below never
    # got a chance to see it, because the write already happened and
    # already failed by the time that line runs.
    it "returns 0 when a converted file's stdout is closed, the same as every other command" do
      workspace.call do
        FileUtils.cp(File.join(convert_fixtures, "rect_and_line.svg"), "a.svg")

        result = closed_stdout do
          described_class.run(%w[convert a.svg --to ps --output -], output: StringIO.new)
        end

        expect(result).to eq(0)
      end
    end
  end

  # Item 04's first real edge, driven through the actual CLI rather than a
  # double -- `Handlers::Metafile#convert` is the only implementation that
  # can produce a genuine converted file and a real `Conversion` end to
  # end. Copies the emf fixture in by absolute path rather than through
  # `workspace`, since that lambda is hardcoded to `spec/fixtures/inspect`.
  describe "convert end to end against a real emf fixture" do
    emf_fixture = File.join(__dir__, "..", "fixtures", "convert", "rect_and_line.emf")

    it "writes the converted file and prints source, target, path and lossiness" do
      workspace.call do
        FileUtils.cp(emf_fixture, "rect_and_line.emf")

        result = nil
        stdout = capture_stdout do
          result = described_class.run(%w[convert rect_and_line.emf --to svg --output out.svg])
        end

        expect(result).to eq(0)
        expect(File.size("out.svg")).to be > 0
        expect(stdout).to eq("rect_and_line.emf -> svg: out.svg (unknown)\n")
      end
    end

    # Plan card 04: lossy and unknown conversions warn on stderr; the stdout
    # summary line is unchanged.
    it "warns on stderr that an unknown conversion has unknown lossiness" do
      workspace.call do
        FileUtils.cp(emf_fixture, "rect_and_line.emf")

        expect { described_class.run(%w[convert rect_and_line.emf --to svg --output out.svg]) }
          .to output("claricle: warning: rect_and_line.emf -> svg has unknown lossiness\n").to_stderr
      end
    end

    {
      "gradient_linear" => ["lossy", "claricle: warning: a.svg -> ps is lossy\n"],
      "rect_and_line" => ["lossless", ""]
    }.each do |fixture, (lossiness, expected)|
      it "writes the expected stderr for a #{lossiness} conversion" do
        workspace.call do
          FileUtils.cp(File.join(convert_fixtures, "#{fixture}.svg"), "a.svg")

          expect { described_class.run(%w[convert a.svg --to ps --output out.ps]) }
            .to output(expected).to_stderr
        end
      end
    end

    it "stays silent on stderr under --json even for a lossy conversion" do
      workspace.call do
        FileUtils.cp(File.join(convert_fixtures, "gradient_linear.svg"), "a.svg")

        expect { described_class.run(%w[convert a.svg --to ps --output out.ps --json]) }
          .not_to output.to_stderr
      end
    end

    # The convert half of the defect code: boom.rb's `convert` raises
    # outside every allowlist, through the real executable.
    it "exits 4 when the handler raises outside its allowlist, and says what" do
      stdout, stderr, code = claricle_with_handler(
        boom_handler, %w[convert a.boom --to svg --output out.svg], files: { "a.boom" => "BOOM defect\n" }
      )

      expect([code, stdout]).to eq([4, ""])
      expect(stderr).to end_with("claricle: a.boom: handler defect for svg\n")
    end

    it "emits a Conversion-shaped BatchItem under --json, with no bare nil fields" do
      workspace.call do
        FileUtils.cp(emf_fixture, "rect_and_line.emf")

        rendered = capture_stdout do
          described_class.run(%w[convert rect_and_line.emf --to eps --output out.eps --json])
        end
        items = JSON.parse(rendered)

        expect(items.length).to eq(1)
        expect(items.first["result"]).to eq(
          "source_path" => "rect_and_line.emf", "source_format" => "emf",
          "target_format" => "eps", "lossiness" => "unknown", "output_path" => "out.eps"
        )
      end
    end
  end

  # Driven against envelopes built here rather than a real handler's
  # output -- the same way the dimension rows above are -- so the
  # presenter's own rendering rules stay pinned independently of what any
  # one handler happens to report.
  describe "the presenter's conformance rows" do
    let(:presenter) { Claricle.const_get(:Cli).const_get(:Presenter) }

    def item(path, valid_issues, exit_code: 0)
      Claricle::Models::BatchItem.new(
        path: path, exit_code: exit_code,
        result: Claricle::Models::Report.new(source_path: path, issues: valid_issues)
      )
    end

    it "prints the path and the verdict, and nothing else, for a clean file" do
      expect(presenter.conformance([item("a.png", [])])).to eq("a.png: yes")
    end

    it "prints the tri-state verdict it was given" do
      warned = item("a.png", [Claricle::Models::Issue.new(severity: "warning", message: "m")],
                    exit_code: 0)

      expect(presenter.conformance([warned])).to start_with("a.png: suspicious")
    end

    it "prints severity, code and message on an issue's line" do
      issue = Claricle::Models::Issue.new(severity: "error", code: "png.crc",
                                          message: "CRC error in IDAT chunk")

      expect(presenter.conformance([item("a.png", [issue], exit_code: 1)]))
        .to eq("a.png: no\n  error [png.crc] CRC error in IDAT chunk")
    end

    # Only the fields that are populated: printing all six would spell out
    # four nils, and printing none would lose the two that were measured.
    it "prints only the location fields that are populated" do
      located = Claricle::Models::Issue.new(
        severity: "error", code: "png.crc", message: "bad",
        location: Claricle::Models::Location.new(chunk: "IDAT", byte_offset: 33)
      )
      rendered = presenter.conformance([item("a.png", [located], exit_code: 1)])

      expect(rendered).to include("(chunk: IDAT, byte_offset: 33)")
      expect(rendered).not_to include("line")
      expect(rendered).not_to include("node_path")
    end

    it "prints no parentheses for an issue with no location at all" do
      bare = Claricle::Models::Issue.new(severity: "info", code: "c", message: "m")

      expect(presenter.conformance([item("a.png", [bare])])).to eq("a.png: yes\n  info [c] m")
    end

    # Issue#code is optional. Printing `[]` for an absent one would read
    # as a code nobody chose rather than one the delegate never reported
    # -- the same rule `location` already follows for its own six fields.
    it "prints no brackets for an issue with no code at all" do
      codeless = Claricle::Models::Issue.new(severity: "info", message: "m")

      expect(presenter.conformance([item("a.png", [codeless])])).to eq("a.png: yes\n  info m")
    end

    # An issue's message reaches here from a file by way of a delegate, and
    # a control character in it can forge a line of Claricle's own shape --
    # the same hazard the metadata rows above escape.
    it "escapes a control character out of an issue's message" do
      forged = Claricle::Models::Issue.new(severity: "error", code: "c",
                                           message: "a\nerror: forged")

      expect(presenter.conformance([item("a.png", [forged], exit_code: 1)]))
        .to eq("a.png: no\n  error [c] a\\x0Aerror: forged")
    end

    it "renders one stderr line per failed file and none for a clean one" do
      failed = Claricle::Models::BatchItem.new(
        path: "b.eps", exit_code: 3,
        error: Claricle::Models::BatchError.new(code: "Claricle::UnsupportedFormat",
                                                message: "format :eps is not supported")
      )

      expect(presenter.conformance_failures([item("a.png", []), failed]))
        .to eq(["claricle: b.eps: format :eps is not supported"])
    end
  end

  # The executable is the only place `exit` is called, and nothing above
  # would notice if it stopped passing the runner's result through.
  describe "exe/claricle" do
    root = File.expand_path("../..", __dir__)

    run_exe = lambda do |*args|
      system(RbConfig.ruby, "-I#{File.join(root, "lib")}", File.join(root, "exe", "claricle"),
             *args, out: File::NULL, err: File::NULL)
      $CHILD_STATUS.exitstatus
    end

    it "exits 0 for version" do
      expect(run_exe.call("version")).to eq(0)
    end

    it "exits with the runner's status for an unknown command" do
      expect(run_exe.call("nope")).to eq(2)
    end

    it "exits 2 for malformed argv text" do
      argument = "\xC3".b.force_encoding(Encoding::UTF_8)

      expect(run_exe.call(argument)).to eq(2)
    end
  end

  describe "the exit map" do
    before { stub_const("Claricle::Cli", probe) }

    # TODO.plan/01-core.md requires every named error to inherit
    # Claricle::Error. A direct StandardError subclass would keep every
    # exit-code mapping below green while silently dropping that.
    it "maps InvocationError and ConversionError through Claricle::Error" do
      expect(Claricle::InvocationError).to be < Claricle::Error
      expect(Claricle::ConversionError).to be < Claricle::Error
    end

    {
      2 => %w[enoent invocation],
      3 => %w[unknown unsupported],
      4 => %w[conversion standard argument load syntax stack]
    }.each do |code, names|
      names.each do |name|
        it "maps #{name} to #{code}" do
          expect(run.call(["boom", name])).to eq(code)
        end
      end
    end

    it "maps an unknown command to 2, through Thor" do
      expect(run.call(["nope"])).to eq(2)
    end

    # Measured as Thor::InvocationError -- the collision with
    # Claricle::InvocationError, exercised for real.
    it "maps a wrong-arity invocation to 2" do
      expect(run.call(%w[ok extra])).to eq(2)
    end

    it "rejects malformed positional text before invoking the command" do
      argument = "\xC3".b.force_encoding(Encoding::UTF_8)
      accepted_arguments.clear

      expect(run.call(["accept", argument])).to eq(2)
      expect(accepted_arguments).to be_empty
    end

    it "maps an operation's broken pipe to 4" do
      expect(run.call(["broken_pipe"])).to eq(4)
    end
  end

  describe "exits that are not errors" do
    before { stub_const("Claricle::Cli", probe) }

    it "returns the status a command exited with" do
      expect(run.call(%w[quit 7])).to eq(7)
    end

    # `exit 256` reports SUCCESS at the shell, so an out-of-range status
    # cannot be passed straight through.
    it "refuses a status that is not a byte" do
      expect(run.call(%w[quit 256])).to eq(4)
      expect(run.call(%w[quit -1])).to eq(4)
    end

    it "lets Interrupt propagate rather than mapping it" do
      expect { run.call(%w[boom interrupt]) }.to raise_error(Interrupt)
    end

    it "never raises SystemExit itself" do
      %w[enoent unknown standard load stack].each do |name|
        expect { run.call(["boom", name]) }.not_to raise_error
      end
    end
  end

  describe "output" do
    before { stub_const("Claricle::Cli", probe) }

    it "writes the message to the given stream, not stdout" do
      stream = StringIO.new
      expect { described_class.run(%w[boom standard], output: stream) }
        .not_to output.to_stdout
      expect(stream.string).to include("plain")
    end

    # "claricle: missing gem" is not much help when the class was
    # LoadError, so an unexpected failure names its class.
    it "names the class of an unexpected failure" do
      stream = StringIO.new
      described_class.run(%w[boom load], output: stream)
      expect(stream.string).to eq("claricle: LoadError: missing gem\n")
    end

    it "reports an unexpected failure without trusting its class readers" do
      error = disguised_error.new("masked")

      expect(described_class.send(:error_message, error))
        .to match(/\Aclaricle: #<Class:0x\h+>: masked\z/)
    end

    # A mapped Claricle error already reads as a sentence.
    # `output.puts` runs inside a rescue body, so nothing above catches
    # it. With stderr on a closed pipe the EPIPE escaped `run` and the
    # executable exited 1 -- the code the README reserves for a
    # nonconformant file. Both an original 2 and an original 4 are driven,
    # so a fix that flattens every status to one code cannot pass.
    describe "when the diagnostic cannot be written" do
      def closed_pipe
        reader, writer = IO.pipe
        reader.close
        writer
      end

      it "still returns the invocation status" do
        expect(described_class.run(["nope"], output: closed_pipe)).to eq(2)
      end

      it "still returns the unexpected-failure status" do
        expect(described_class.run(%w[boom standard], output: closed_pipe)).to eq(4)
      end

      it "does not let the write error escape" do
        expect { described_class.run(["nope"], output: closed_pipe) }.not_to raise_error
      end
    end

    it "does not name the class of a mapped error" do
      stream = StringIO.new
      described_class.run(%w[boom unknown], output: stream)
      expect(stream.string).to eq("claricle: no signature\n")
    end

    {
      "unknown_utf16" => [3, "claricle: no signature\n"],
      "standard_utf16" => [4, "claricle: StandardError: delegate failure\n"],
      "standard_utf7" => [4, "claricle: StandardError: converter missing\n"],
      "standard_invalid_utf8" => [4, "claricle: StandardError: invalid \uFFFD\n"],
      "standard_binary" => [4, "claricle: StandardError: binary \uFFFD\n"]
    }.each do |name, (code, message)|
      it "normalizes #{name} output without changing its status" do
        stream = StringIO.new

        expect(described_class.run(["boom", name], output: stream)).to eq(code)
        expect(stream.string).to eq(message)
        expect(stream.string).to be_valid_encoding
      end
    end
  end
end
