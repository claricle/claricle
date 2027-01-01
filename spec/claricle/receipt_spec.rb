# frozen_string_literal: true

require "base64"
require "digest"
require "fileutils"
require "json"
require "openssl"
require "stringio"
require "tmpdir"

RSpec.describe "verifiable conversion receipts" do
  fixtures = File.expand_path("../fixtures", __dir__)
  emf_fixture = File.join(fixtures, "convert/rect_and_line.emf")
  svg_fixture = File.join(fixtures, "convert/rect_and_line.svg")
  emf_bytes = File.binread(emf_fixture)
  svg_bytes = File.binread(svg_fixture)

  # `def` rather than `let`: it takes arguments, and a block parameter of a
  # `let` receives the example, not the call.
  def build_receipt(source_bytes: "<svg/>", target_bytes: "EMF", **overrides)
    defaults = {
      source_format: :svg, source_bytes: source_bytes,
      target_format: :emf, target_bytes: target_bytes,
      lossiness: "unknown"
    }
    Claricle::Receipt.build(**defaults, **overrides)
  end

  def json_of(receipt)
    JSON.parse(receipt.to_json)
  end

  def float_values(value)
    case value
    when Hash then value.values.flat_map { |item| float_values(item) }
    when Array then value.flat_map { |item| float_values(item) }
    when Float then [value]
    else []
    end
  end

  def with_workspace(*sources)
    Dir.mktmpdir do |dir|
      sources.each { |name, source| FileUtils.cp(source, File.join(dir, name)) }
      Dir.chdir(dir) { yield dir }
    end
  end

  def run_cli(*argv)
    previous_stdout = $stdout
    previous_stderr = $stderr
    $stdout = StringIO.new
    errors = StringIO.new
    $stderr = errors
    code = Claricle::Cli::Runner.run(argv, output: errors)
    [$stdout.string, errors.string, code]
  ensure
    $stdout = previous_stdout
    $stderr = previous_stderr
  end

  describe "the receipt model" do
    it "builds the documented schema in fixed key order" do
      receipt = build_receipt(
        source_bytes: emf_bytes, target_bytes: svg_bytes,
        source_format: :emf, target_format: :svg,
        lossiness: "lossy",
        loss: [{ "code" => "text-style", "detail" => "weight" }],
        source_path: "/tmp/deep/diagram.emf"
      )
      json = json_of(receipt)

      expect(json.keys).to eq(%w[schema schema_version tool source target lossiness loss])
      expect(json["schema"]).to eq("claricle.receipt")
      expect(json["schema_version"]).to eq(1)
      expect(json["tool"]).to eq("name" => "claricle", "version" => Claricle::VERSION)
      expect(json["source"]).to eq(
        "format" => "emf",
        "sha256" => Digest::SHA256.hexdigest(emf_bytes),
        "byte_size" => emf_bytes.bytesize,
        "path" => "diagram.emf"
      )
      expect(json["target"]).to eq(
        "format" => "svg",
        "sha256" => Digest::SHA256.hexdigest(svg_bytes),
        "byte_size" => svg_bytes.bytesize
      )
      expect(json["lossiness"]).to eq("lossy")
      expect(json["loss"]).to eq([{ "code" => "text-style", "detail" => "weight" }])
    end

    it "records only the source basename, never its directory" do
      receipt = build_receipt(source_path: "/private/var/tmp/secret/dir/diagram.emf")

      expect(json_of(receipt).fetch("source").fetch("path")).to eq("diagram.emf")
    end

    it "omits the source path entirely when none was given" do
      expect(json_of(build_receipt).fetch("source")).not_to have_key("path")
    end

    it "emits no issued_at unless the caller supplies one, across a clock tick" do
      first = build_receipt(source_bytes: emf_bytes, target_bytes: svg_bytes)
      sleep 1.1
      second = build_receipt(source_bytes: emf_bytes, target_bytes: svg_bytes)

      expect(first.to_json).to eq(second.to_json)
      expect(json_of(first)).not_to have_key("issued_at")
    end

    it "serializes two builds to byte-identical canonical UTF-8 JSON" do
      loss = [{ "code" => "text-style", "detail" => "é" }]
      first = build_receipt(lossiness: "lossy", loss: loss)
      second = build_receipt(lossiness: "lossy", loss: loss)

      expect(first.to_json).to eq(second.to_json)
      expect(first.to_json.encoding).to eq(Encoding::UTF_8)
      expect(first.to_json).to include(%("detail":"é"))
      expect(float_values(JSON.parse(first.to_json))).to be_empty
    end

    it "round-trips through JSON without changing its bytes" do
      receipt = build_receipt(lossiness: "lossy", loss: [{ "code" => "a", "detail" => "b" }],
                              issued_at: "2026-12-31T12:00:00Z")
      reloaded = Claricle::Receipt.from_json(receipt.to_json)

      expect(reloaded.to_json).to eq(receipt.to_json)
      expect(reloaded).to eq(receipt)
    end

    it "refuses a schema name or version it does not define" do
      json = json_of(build_receipt)
      json["schema"] = "someone.else"
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /schema/)

      json = json_of(build_receipt)
      json["schema_version"] = 2
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /schema_version/)

      json = json_of(build_receipt)
      json["schema_version"] = 1.0
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /schema_version/)
    end

    it "refuses a malformed digest, byte size, format or lossiness" do
      json = json_of(build_receipt)
      json["target"]["sha256"] = "not-a-digest"
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /sha256/)

      json = json_of(build_receipt)
      json["target"]["byte_size"] = 1.5
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /byte_size/)

      json = json_of(build_receipt)
      json["target"]["format"] = "SVG"
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /format/)

      json = json_of(build_receipt)
      json["lossiness"] = "maybe"
      expect { Claricle::Receipt.from_json(JSON.generate(json)) }
        .to raise_error(Lutaml::Model::ValidationError, /lossiness/)
    end

    it "refuses a receipt missing a required section" do
      attrs = {
        schema: "claricle.receipt", schema_version: 1,
        tool: build_receipt.tool, source: build_receipt.source, target: build_receipt.target,
        lossiness: "unknown"
      }
      %i[tool source target lossiness].each do |field|
        expect { Claricle::Receipt.new(attrs.except(field)) }
          .to raise_error(Lutaml::Model::ValidationError, /#{field}/)
      end
    end

    it "records loss entries in order, keeping only code and detail" do
      loss = [
        { "code" => "text-style", "detail" => "weight", "elements" => [{ "text" => "title" }] },
        { "code" => "no-pages" }
      ]
      json = json_of(build_receipt(lossiness: "lossy", loss: loss))

      expect(json["loss"]).to eq(
        [{ "code" => "text-style", "detail" => "weight" }, { "code" => "no-pages" }]
      )
    end

    it "normalizes a nil loss report to an empty list" do
      expect(json_of(build_receipt(loss: nil))["loss"]).to eq([])
    end

    it "accepts loss entries written with symbol keys" do
      receipt = build_receipt(lossiness: "lossy", loss: [{ code: "a", detail: "b" }])

      expect(json_of(receipt)["loss"]).to eq([{ "code" => "a", "detail" => "b" }])
    end

    it "refuses a loss entry without a code" do
      expect { build_receipt(loss: [{ "detail" => "x" }]) }
        .to raise_error(Lutaml::Model::ValidationError, /code/)
    end

    it "refuses non-String bytes or a non-Array loss" do
      expect do
        Claricle::Receipt.build(source_format: :svg, source_bytes: 1, target_format: :emf,
                                target_bytes: "x", lossiness: "unknown")
      end.to raise_error(ArgumentError, /source_bytes/)

      expect do
        Claricle::Receipt.build(source_format: :svg, source_bytes: "x", target_format: :emf,
                                target_bytes: "y", lossiness: "unknown", loss: "nope")
      end.to raise_error(ArgumentError, /loss/)
    end

    describe "issued_at" do
      it "normalizes a Time to UTC ISO 8601" do
        receipt = build_receipt(issued_at: Time.new(2026, 12, 31, 13, 0, 0, "+01:00"))

        expect(json_of(receipt)["issued_at"]).to eq("2026-12-31T12:00:00Z")
      end

      it "keeps a String with a UTC offset exactly as supplied" do
        %w[2026-12-31T12:00:00Z 2026-12-31T13:00:00+01:00].each do |value|
          expect(json_of(build_receipt(issued_at: value))["issued_at"]).to eq(value)
        end
      end

      it "places issued_at after loss and before signature" do
        key = OpenSSL::PKey.generate_key("ED25519")
        receipt = build_receipt(issued_at: "2026-12-31T12:00:00Z").sign(key)

        expect(json_of(receipt).keys)
          .to eq(%w[schema schema_version tool source target lossiness loss issued_at signature])
      end

      it "refuses a timestamp with no UTC offset" do
        ["2026-12-31T12:00:00", "2026-12-31 12:00:00 UTC", "not a time", 1].each do |value|
          expect { build_receipt(issued_at: value) }
            .to raise_error(Lutaml::Model::ValidationError, /issued_at/)
        end
      end
    end
  end

  describe "verification" do
    it "accepts matching output bytes and exposes the parsed receipt" do
      receipt = build_receipt(source_format: :emf, source_bytes: emf_bytes,
                              target_format: :svg, target_bytes: svg_bytes, lossiness: "lossless")
      result = Claricle::Receipt.verify(receipt.to_json, svg_bytes)

      expect(result).to be_a(Claricle::Receipt::Verification)
      expect(result).to be_valid
      expect(result.errors).to eq([])
      expect(result.receipt.to_json).to eq(receipt.to_json)
    end

    it "detects a tampered output byte of the same length by its hash" do
      receipt = build_receipt(target_format: :svg, target_bytes: svg_bytes)
      tampered = svg_bytes.sub("#ff0000", "#ff0001")
      expect(tampered.bytesize).to eq(svg_bytes.bytesize)
      result = Claricle::Receipt.verify(receipt.to_json, tampered)

      expect(result).not_to be_valid
      expect(result.errors.length).to eq(1)
      expect(result.errors.first).to match(/sha256 does not match/)
    end

    it "detects a truncated output by both hash and byte size" do
      receipt = build_receipt(target_format: :svg, target_bytes: svg_bytes)
      result = Claricle::Receipt.verify(receipt.to_json, svg_bytes[0..-10])

      expect(result).not_to be_valid
      expect(result.errors).to include(match(/byte size does not match/))
      expect(result.errors).to include(match(/sha256 does not match/))
    end

    it "detects output bytes of another format" do
      receipt = build_receipt(target_format: :svg, target_bytes: svg_bytes)
      result = Claricle::Receipt.verify(receipt.to_json, emf_bytes)

      expect(result).not_to be_valid
      expect(result.errors).to include(match(/format does not match receipt.*detected emf/))
    end

    it "rejects output bytes whose hash matches but format is unrecognised" do
      receipt = build_receipt(target_format: :svg, target_bytes: "not an image")
      result = Claricle::Receipt.verify(receipt.to_json, "not an image")

      expect(result).not_to be_valid
      expect(result.errors).to eq(["output bytes match no known format"])
    end

    it "accepts a qr receipt over its canonical PNG bytes" do
      qr_bytes = File.binread(File.join(fixtures, "convert/qr.png"))
      receipt = build_receipt(target_format: :qr, target_bytes: qr_bytes)

      expect(Claricle::Receipt.verify(receipt.to_json, qr_bytes)).to be_valid
    end

    it "rejects a receipt whose target format contradicts the output bytes" do
      receipt = build_receipt(target_format: :svg, target_bytes: svg_bytes)
      json = json_of(receipt)
      json["target"]["format"] = "emf"
      result = Claricle::Receipt.verify(JSON.generate(json), svg_bytes)

      expect(result).not_to be_valid
      expect(result.errors).to include(match(/format does not match receipt.*detected svg/))
    end

    {
      "malformed JSON" => ["not json", /invalid receipt/],
      "a JSON array" => ["[]", /expected a JSON object/],
      "an empty object" => ["{}", /Missing required attribute/]
    }.each do |label, (json, message)|
      it "reports #{label} as an invalid receipt" do
        result = Claricle::Receipt.verify(json, svg_bytes)

        expect(result).not_to be_valid
        expect(result.receipt).to be_nil
        expect(result.errors.first).to match(message)
      end
    end

    it "reports an unknown schema or version as an invalid receipt" do
      receipt = build_receipt(target_format: :svg, target_bytes: svg_bytes)
      json = json_of(receipt)
      json["schema"] = "other.receipt"
      result = Claricle::Receipt.verify(JSON.generate(json), svg_bytes)

      expect(result.errors.first).to match(/invalid receipt.*schema/)

      json = json_of(receipt)
      json["schema_version"] = 2
      result = Claricle::Receipt.verify(JSON.generate(json), svg_bytes)

      expect(result.errors.first).to match(/invalid receipt.*schema_version/)
    end

    it "rejects a receipt claiming the wrong byte size" do
      receipt = build_receipt(target_format: :svg, target_bytes: svg_bytes)
      json = json_of(receipt)
      json["target"]["byte_size"] = json["target"]["byte_size"] + 1
      result = Claricle::Receipt.verify(JSON.generate(json), svg_bytes)

      expect(result).not_to be_valid
      expect(result.errors).to include(match(/byte size does not match/))
    end

    it "refuses non-String arguments at the API boundary" do
      expect { Claricle::Receipt.verify({}, svg_bytes) }
        .to raise_error(ArgumentError, /receipt_json/)
      expect { Claricle::Receipt.verify(build_receipt.to_json, nil) }
        .to raise_error(ArgumentError, /output_bytes/)
    end
  end

  describe "optional Ed25519 signing" do
    let(:key) { OpenSSL::PKey.generate_key("ED25519") }
    let(:receipt) { build_receipt(target_format: :svg, target_bytes: svg_bytes) }

    it "signs deterministically and leaves the unsigned receipt unchanged" do
      first = receipt.sign(key)
      second = receipt.sign(key)

      expect(first).to be_signed
      expect(receipt).not_to be_signed
      expect(first.unsigned.to_json).to eq(receipt.to_json)
      expect(first.to_json).to eq(second.to_json)
      expect(json_of(first)["signature"]).to eq(
        "alg" => "ed25519",
        "value" => Base64.strict_encode64(Base64.strict_decode64(json_of(first)["signature"]["value"]))
      )
      expect(Base64.strict_decode64(json_of(first)["signature"]["value"]).bytesize).to eq(64)
    end

    it "verifies with the private key, its public key and PEM strings" do
      signed = receipt.sign(key)

      [key, key.public_to_pem, key.private_to_pem].each do |material|
        expect(Claricle::Receipt.verify(signed.to_json, svg_bytes, verify_key: material)).to be_valid
      end
    end

    it "detects a tampered field in a signed receipt" do
      signed = receipt.sign(key).to_json.sub(%("lossiness":"unknown"), %("lossiness":"lossy"))
      result = Claricle::Receipt.verify(signed, svg_bytes, verify_key: key)

      expect(result).not_to be_valid
      expect(result.errors).to eq(["receipt signature does not verify"])
    end

    it "detects a signature from another key" do
      signed = receipt.sign(key)
      other = OpenSSL::PKey.generate_key("ED25519")

      expect(Claricle::Receipt.verify(signed.to_json, svg_bytes, verify_key: other)).not_to be_valid
    end

    it "requires a verification key for a signed receipt, and a signature for a key" do
      signed = receipt.sign(key)
      without_key = Claricle::Receipt.verify(signed.to_json, svg_bytes)
      unsigned_with_key = Claricle::Receipt.verify(receipt.to_json, svg_bytes, verify_key: key)

      expect(without_key.errors).to eq(["receipt is signed; a verification key is required"])
      expect(unsigned_with_key.errors).to eq(["receipt is not signed"])
    end

    it "refuses a key that is not Ed25519 and unreadable PEM" do
      rsa = OpenSSL::PKey::RSA.new(2048)

      expect { receipt.sign(rsa) }.to raise_error(Claricle::InvocationError, /Ed25519/)
      expect { Claricle::Receipt.verify(receipt.sign(key).to_json, svg_bytes, verify_key: rsa) }
        .to raise_error(Claricle::InvocationError, /Ed25519/)
      expect { receipt.sign("not a key") }
        .to raise_error(Claricle::InvocationError, /not usable/)
    end
  end

  describe "Claricle.convert with a receipt" do
    it "writes <output>.receipt.json beside the output when receipt: true" do
      with_workspace(["diagram.emf", emf_fixture]) do |dir|
        conversion = Claricle.convert("diagram.emf", to: :svg, receipt: true)

        expect(conversion.output_path).to eq("./diagram.svg")
        expect(Dir.children(dir).sort).to eq(%w[diagram.emf diagram.svg diagram.svg.receipt.json])
        json = JSON.parse(File.read("diagram.svg.receipt.json"))
        expect(json["source"]).to include("format" => "emf", "path" => "diagram.emf")
        expect(json["target"]).to include("format" => "svg")
        expect(Claricle::Receipt.verify(File.read("diagram.svg.receipt.json"),
                                        File.binread("diagram.svg"))).to be_valid
      end
    end

    it "writes the receipt to an explicit path" do
      with_workspace(["diagram.emf", emf_fixture]) do |dir|
        Claricle.convert("diagram.emf", to: :svg, output: "out.svg", receipt: "proof.json")

        expect(Dir.children(dir).sort).to eq(%w[diagram.emf out.svg proof.json])
        expect(Claricle::Receipt.verify(File.read("proof.json"), File.binread("out.svg"))).to be_valid
      end
    end

    it "leaves the existing convert behaviour untouched without receipt:" do
      with_workspace(["diagram.emf", emf_fixture]) do |dir|
        Claricle.convert("diagram.emf", to: :svg)

        expect(Dir.children(dir).sort).to eq(%w[diagram.emf diagram.svg])
      end
    end

    it "produces byte-identical receipts across runs, even after a clock tick" do
      first = nil
      second = nil
      with_workspace(["diagram.emf", emf_fixture]) do
        Claricle.convert("diagram.emf", to: :svg, receipt: "proof.json")
        first = File.binread("proof.json")
      end
      sleep 1.1
      with_workspace(["diagram.emf", emf_fixture]) do
        Claricle.convert("diagram.emf", to: :svg, receipt: "proof.json")
        second = File.binread("proof.json")
      end

      expect(first).to eq(second)
    end

    it "records issued_at when supplied and omits it otherwise" do
      with_workspace(["diagram.emf", emf_fixture]) do
        timed = { output: "a.svg", receipt: "a.json", issued_at: "2026-12-31T12:00:00Z" }
        Claricle.convert("diagram.emf", to: :svg, **timed)
        Claricle.convert("diagram.emf", to: :svg, output: "b.svg", receipt: "b.json")

        expect(JSON.parse(File.read("a.json"))["issued_at"]).to eq("2026-12-31T12:00:00Z")
        expect(JSON.parse(File.read("b.json"))).not_to have_key("issued_at")
      end
    end

    it "signs with sign_key: and verifies with the matching public key" do
      key = OpenSSL::PKey.generate_key("ED25519")
      with_workspace(["diagram.emf", emf_fixture]) do
        Claricle.convert("diagram.emf", to: :svg, receipt: "proof.json", sign_key: key)

        result = Claricle::Receipt.verify(File.read("proof.json"), File.binread("diagram.svg"),
                                          verify_key: key.public_to_pem)
        expect(result).to be_valid
        expect(JSON.parse(File.read("proof.json"))).to have_key("signature")
      end
    end

    it "captures the lossy verdict of a Ruby handler conversion" do
      gradient = File.join(fixtures, "convert/gradient_linear.svg")
      with_workspace(["a.svg", gradient]) do
        Claricle.convert("a.svg", to: :emf, output: "a.emf", receipt: "a.json")
        json = JSON.parse(File.read("a.json"))

        expect(json["lossiness"]).to eq("lossy")
        expect(json["loss"]).to eq([])
      end
    end

    it "records the hub loss entries of a lossy conversion" do
      skip "claricle-ffi hub library not loadable" unless Claricle::Native.available?

      with_workspace(["a.svg", svg_fixture]) do
        conversion = Claricle.convert("a.svg", to: :pdf, output: "a.pdf", receipt: "a.json")
        json = JSON.parse(File.read("a.json"))

        expect(conversion.loss).not_to be_empty
        expect(json["lossiness"]).to eq("lossy")
        expect(json["loss"]).to eq(
          conversion.loss.map do |entry|
            { "code" => entry["code"], "detail" => entry["detail"] }.compact
          end
        )
        expect(Claricle::Receipt.verify(File.read("a.json"), File.binread("a.pdf"))).to be_valid
      end
    end

    it "writes no output and no receipt when the conversion fails" do
      with_workspace(["a.png", File.join(fixtures, "inspect/valid.png")]) do |dir|
        expect { Claricle.convert("a.png", to: :wmf, receipt: true) }
          .to raise_error(Claricle::UnsupportedFormat)
        expect(Dir.children(dir)).to eq(%w[a.png])
      end
    end

    it "refuses issued_at or sign_key without a receipt" do
      with_workspace(["diagram.emf", emf_fixture]) do
        expect { Claricle.convert("diagram.emf", to: :svg, issued_at: "2026-12-31T12:00:00Z") }
          .to raise_error(Claricle::InvocationError, /--issued-at needs --receipt/)
        expect { Claricle.convert("diagram.emf", to: :svg, sign_key: "pem") }
          .to raise_error(Claricle::InvocationError, /--sign-key needs --receipt/)
      end
    end

    it "preflights the receipt path like any other destination" do
      with_workspace(["diagram.emf", emf_fixture]) do
        File.write("proof.json", "taken")

        expect { Claricle.convert("diagram.emf", to: :svg, receipt: "proof.json") }
          .to raise_error(Claricle::InvocationError, /output file exists: proof.json/)
        expect(File.exist?("diagram.svg")).to be(false)

        Claricle.convert("diagram.emf", to: :svg, receipt: "proof.json", force: true)
        expect(Claricle::Receipt.verify(File.read("proof.json"), File.binread("diagram.svg")))
          .to be_valid
      end
    end

    it "refuses a receipt that would overwrite the output or the source" do
      with_workspace(["diagram.emf", emf_fixture]) do
        expect { Claricle.convert("diagram.emf", to: :svg, output: "out.svg", receipt: "out.svg") }
          .to raise_error(Claricle::InvocationError, /two outputs are the same file/)
        input_overwrite = { output: "out.svg", receipt: "diagram.emf", force: true }
        expect { Claricle.convert("diagram.emf", to: :svg, **input_overwrite) }
          .to raise_error(Claricle::InvocationError, /overwrite an input/)
      end
    end

    it "refuses receipt: true with stdout and a receipt path of -" do
      with_workspace(["diagram.emf", emf_fixture]) do
        expect { Claricle.convert("diagram.emf", to: :svg, output: "-", receipt: true) }
          .to raise_error(Claricle::InvocationError, /explicit file/)
        expect { Claricle.convert("diagram.emf", to: :svg, output: "out.svg", receipt: "-") }
          .to raise_error(Claricle::InvocationError, /cannot be -/)
      end
    end
  end

  describe "the CLI" do
    it "round-trips convert --receipt and verify-receipt with exit 0" do
      with_workspace(["diagram.emf", emf_fixture]) do
        _stdout, _stderr, convert_code = run_cli(
          "convert", "diagram.emf", "--to", "svg", "--receipt", "proof.json"
        )
        stdout, stderr, verify_code = run_cli(
          "verify-receipt", "proof.json", "--output", "diagram.svg"
        )

        expect(convert_code).to eq(0)
        expect(verify_code).to eq(0)
        expect(stdout).to eq("diagram.svg: valid\n")
        expect(stderr).to eq("")
        expect(File.exist?("diagram.svg")).to be(true)
      end
    end

    it "exits 1 and names the mismatch when the output was tampered with" do
      with_workspace(["diagram.emf", emf_fixture]) do
        run_cli("convert", "diagram.emf", "--to", "svg", "--receipt", "proof.json")
        File.write("diagram.svg", "#{File.read("diagram.svg")}tampered")
        stdout, stderr, code = run_cli(
          "verify-receipt", "proof.json", "--output", "diagram.svg"
        )

        expect(code).to eq(1)
        expect(stdout).to eq("diagram.svg: invalid\n")
        expect(stderr).to include("output sha256 does not match receipt")
        expect(stderr).to include("output byte size does not match receipt")
      end
    end

    it "exits 2 for a bad invocation: missing --output, missing files, no receipt" do
      with_workspace(["diagram.emf", emf_fixture]) do
        run_cli("convert", "diagram.emf", "--to", "svg", "--receipt", "proof.json")

        _stdout, stderr, code = run_cli("verify-receipt", "proof.json")
        expect(code).to eq(2)
        expect(stderr).to include("verify-receipt needs --output FILE")

        _stdout, stderr, code = run_cli("verify-receipt", "missing.json", "--output", "diagram.svg")
        expect(code).to eq(2)
        expect(stderr).to include("missing.json")

        _stdout, stderr, code = run_cli("verify-receipt")
        expect(code).to eq(2)
        expect(stderr).to include("verify-receipt")
      end
    end

    it "rejects the underscore spelling of verify-receipt" do
      _stdout, stderr, code = run_cli("verify_receipt", "proof.json", "--output", "diagram.svg")

      expect(code).to eq(2)
      expect(stderr).to include("Could not find command")
    end

    it "exits 1 for a receipt that is not valid JSON" do
      with_workspace(["diagram.emf", emf_fixture]) do
        run_cli("convert", "diagram.emf", "--to", "svg", "--receipt", "proof.json")
        File.write("proof.json", "not json")
        _stdout, stderr, code = run_cli(
          "verify-receipt", "proof.json", "--output", "diagram.svg"
        )

        expect(code).to eq(1)
        expect(stderr).to include("invalid receipt")
      end
    end

    it "exits 3 and writes neither output nor receipt when the conversion fails" do
      png = File.join(fixtures, "inspect/valid.png")
      with_workspace(["a.png", png]) do |dir|
        _stdout, stderr, code = run_cli(
          "convert", "a.png", "--to", "wmf", "--output", "out.wmf", "--receipt", "proof.json"
        )

        expect(code).to eq(3)
        expect(stderr).to include("not supported")
        expect(Dir.children(dir)).to eq(%w[a.png])
      end
    end

    it "refuses --receipt with more than one source" do
      with_workspace(["a.emf", emf_fixture], ["b.emf", emf_fixture]) do
        _stdout, stderr, code = run_cli(
          "convert", "*.emf", "--to", "svg", "--receipt", "proof.json"
        )

        expect(code).to eq(2)
        expect(stderr).to include("--receipt takes a single source")
      end
    end

    it "refuses --issued-at and --sign-key without --receipt" do
      with_workspace(["diagram.emf", emf_fixture]) do
        _stdout, stderr, code = run_cli(
          "convert", "diagram.emf", "--to", "svg", "--output", "a.svg",
          "--issued-at", "2026-12-31T12:00:00Z"
        )
        expect(code).to eq(2)
        expect(stderr).to include("--issued-at needs --receipt")

        _stdout, stderr, code = run_cli(
          "convert", "diagram.emf", "--to", "svg", "--output", "a.svg", "--sign-key", "key.pem"
        )
        expect(code).to eq(2)
        expect(stderr).to include("--sign-key needs --receipt")
      end
    end

    it "records --issued-at in the receipt" do
      with_workspace(["diagram.emf", emf_fixture]) do
        code = run_cli("convert", "diagram.emf", "--to", "svg", "--receipt", "proof.json",
                       "--issued-at", "2026-12-31T12:00:00Z").last

        expect(code).to eq(0)
        expect(JSON.parse(File.read("proof.json"))["issued_at"]).to eq("2026-12-31T12:00:00Z")
      end
    end

    it "signs with --sign-key and verifies with --verify-key" do
      key = OpenSSL::PKey.generate_key("ED25519")
      with_workspace(["diagram.emf", emf_fixture]) do
        File.write("sign.pem", key.private_to_pem)
        File.write("verify.pem", key.public_to_pem)
        code = run_cli("convert", "diagram.emf", "--to", "svg", "--receipt", "proof.json",
                       "--sign-key", "sign.pem").last
        expect(code).to eq(0)

        stdout, stderr, code = run_cli(
          "verify-receipt", "proof.json", "--output", "diagram.svg", "--verify-key", "verify.pem"
        )
        expect([code, stdout, stderr]).to eq([0, "diagram.svg: valid\n", ""])

        _stdout, stderr, code = run_cli(
          "verify-receipt", "proof.json", "--output", "diagram.svg"
        )
        expect(code).to eq(1)
        expect(stderr).to include("a verification key is required")

        other = OpenSSL::PKey.generate_key("ED25519")
        File.write("other.pem", other.public_to_pem)
        _stdout, stderr, code = run_cli(
          "verify-receipt", "proof.json", "--output", "diagram.svg", "--verify-key", "other.pem"
        )
        expect(code).to eq(1)
        expect(stderr).to include("signature does not verify")
      end
    end

    it "refuses to overwrite an existing receipt without --force" do
      with_workspace(["diagram.emf", emf_fixture]) do
        File.write("proof.json", "taken")
        _stdout, stderr, code = run_cli(
          "convert", "diagram.emf", "--to", "svg", "--output", "out.svg", "--receipt", "proof.json"
        )

        expect(code).to eq(2)
        expect(stderr).to include("output file exists: proof.json")
        expect(File.exist?("out.svg")).to be(false)
      end
    end

    it "prints the receipt command in help" do
      stdout, _stderr, code = run_cli("help", "verify-receipt")

      expect(code).to eq(0)
      expect(stdout).to include("verify-receipt RECEIPT")
      expect(stdout).to include("--output")
    end
  end
end
