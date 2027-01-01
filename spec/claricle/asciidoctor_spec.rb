# frozen_string_literal: true

require_relative "../support/asciidoctor_probe"

RSpec.describe "Claricle::Asciidoctor" do
  def scenario(name)
    skip "asciidoctor gem is not installed in this environment" unless AsciidoctorProbe.available?

    result = AsciidoctorProbe.results.fetch(name)
    expect(result).not_to have_key("error"), "scenario #{name} failed: #{result["error"].inspect}"
    result
  end

  describe "extension registration" do
    it "registers the treeprocessor once under :claricle" do
      info = scenario("register")

      expect(info["claricle_groups"]).to eq(1)
      expect(info["treeprocessor"]).to eq("Claricle::Asciidoctor::Treeprocessor")
      expect(info["conformance_error_superclass"]).to eq("Claricle::Error")
      expect(info["conformance_error_is_claricle_error"]).to be(true)
      expect(info["backends"]).to eq(
        "html5" => "html", "pdf" => "print", "docx" => "print"
      )
      expect(info["formats"]).to eq(%w[.emf .ps .eps .svg])
    end

    it "does not register a second treeprocessor when required twice" do
      info = scenario("no_duplicate_registration")

      expect(info["claricle_groups"]).to eq(1)
      expect(info["target"]).to eq("claricle/figure.svg/html/figure.svg")
      expect(info["nested"]).to be(false)
    end
  end

  describe "the html5 backend" do
    it "publishes real svg, ps, eps and emf images beside each source" do
      info = scenario("html_all_formats")

      expect(info["blocks"].map { |b| b["target"] }).to eq(
        %w[
          claricle/figure.svg/html/figure.svg
          claricle/fig.ps/html/fig.svg
          claricle/fig.eps/html/fig.svg
          claricle/fig.emf/html/fig.svg
        ]
      )
      expect(info["blocks"].map { |b| b["receipt"] }).to all(match(%r{/images/claricle/.+/html/receipt\.json\z}))
      expect(info["blocks"].map { |b| b["legacy_receipt"] }).to eq(info["blocks"].map { |b| b["receipt"] })
      expect(info["html_has_svg_target"]).to be(true)
      expect(info["html_has_emf_target"]).to be(true)
    end

    it "writes a receipt per source directory with the expected conformance verdicts" do
      info = scenario("html_all_formats")

      expect(info["receipts"]["figure.svg"]["outputs"].map { |o| o["format"] }).to eq(["svg"])
      expect(info["receipts"]["figure.svg"]["outputs"].first["conformance"]["status"]).to eq("pass")
      expect(info["receipts"]["fig.ps"]["outputs"].first["conformance"]["status"]).to eq("pass")
      expect(info["receipts"]["fig.eps"]["outputs"].first["conformance"]["status"]).to eq("pass")
      expect(info["receipts"]["fig.emf"]["outputs"].first["conformance"]["status"]).to eq("fail")
      expect(info["files"]).to include(
        "images/claricle/figure.svg/html/figure.svg",
        "images/claricle/figure.svg/html/receipt.json",
        "images/claricle/fig.ps/html/fig.svg",
        "images/claricle/fig.eps/html/fig.svg",
        "images/claricle/fig.emf/html/fig.svg"
      )
    end

    it "warns on a failed check under the default warn policy" do
      info = scenario("html_all_formats")

      expect(info["warnings"].size).to eq(1)
      expect(info["warnings"].first).to include("Claricle conformance failed for fig.emf")
    end

    it "warns instead of raising for a nonconformant figure under the warn policy" do
      info = scenario("nonconformant_warn")

      expect(info["target"]).to eq("claricle/bad.svg/html/bad.svg")
      expect(info["warnings"].size).to eq(1)
      expect(info["warnings"].first).to include("Claricle conformance failed for bad.svg")
      expect(info["receipt_body"]["outputs"].first["conformance"]["status"]).to eq("fail")
    end

    it "raises ConformanceError under the error policy" do
      info = scenario("nonconformant_error")

      expect(info["raised"]["class"]).to eq("Claricle::Asciidoctor::ConformanceError")
      expect(info["raised"]["message"]).to include("Claricle conformance failed for bad.svg")
    end
  end

  describe "policy attributes" do
    it "accepts the legacy vectory-conformance attribute for warn and error" do
      info = scenario("legacy_policy")

      expect(info["error_policy"]["class"]).to eq("Claricle::Asciidoctor::ConformanceError")
      expect(info["warn_policy"]["warnings"].size).to eq(1)
      expect(info["warn_policy"]["target"]).to eq("claricle/bad.svg/html/bad.svg")
    end

    it "refuses a policy value other than warn or error, naming the attribute used" do
      info = scenario("invalid_policy")

      expect(info["claricle-conformance"]["class"]).to eq("ArgumentError")
      expect(info["claricle-conformance"]["message"])
        .to include("claricle-conformance must be warn or error")
      expect(info["vectory-conformance"]["class"]).to eq("ArgumentError")
      expect(info["vectory-conformance"]["message"])
        .to include("vectory-conformance must be warn or error")
    end
  end

  describe "the pdf and docx backends" do
    it "publishes the print target and rewrites the target to the rendered png" do
      info = scenario("print_backends")

      %w[pdf docx].each do |backend|
        result = info.fetch(backend)
        expect(result["backend"]).to eq(backend)
        expect(result["target"]).to eq("claricle/figure.svg/print/figure.png")
        expect(result["receipt"]).to include("images/claricle/figure.svg/print/receipt.json")
        expect(result["legacy_receipt"]).to eq(result["receipt"])
        expect(result["receipt_body"]["outputs"].map { |o| o["format"] }).to eq(%w[eps png])
        expect(result["files"]).to eq(%w[figure.eps figure.png receipt.json])
      end
    end
  end
end
