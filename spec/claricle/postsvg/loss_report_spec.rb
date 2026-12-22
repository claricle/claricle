# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

# The loss report of a conversion, as the public API returns it.
RSpec.describe "conversion loss report" do # rubocop:disable RSpec/DescribeClass
  let(:lossy_ps) do
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      mystery (A) true charpath
      newpath 0 0 moveto 10 10 lineto stroke
    PS
  end
  let(:exact_ps) do
    <<~PS
      %!PS-Adobe-3.0
      %%BoundingBox: 0 0 100 100
      newpath 0 0 moveto 10 10 lineto stroke
    PS
  end
  let(:lossy_svg) do
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">' \
      '<rect width="10" height="10" rx="2"/></svg>'
  end
  let(:exact_svg) do
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">' \
      '<rect width="4" height="4"/></svg>'
  end

  it "returns the converted output and its ledger together" do
    svg, ledger = Claricle::Postsvg.to_svg_with_ledger(lossy_ps)

    expect(svg).to eq(Claricle::Postsvg.to_svg(lossy_ps))
    expect(ledger.entries.map { |entry| [entry.feature, entry.kind] })
      .to eq([["mystery", :dropped], ["charpath", :dropped]])
  end

  it "returns the ledger of the reverse direction" do
    ps, ledger = Claricle::Postsvg.to_ps_with_ledger(lossy_svg)

    expect(ps).to eq(Claricle::Postsvg.to_ps(lossy_svg))
    expect(ledger.entries.map(&:feature)).to eq(["rect rx/ry"])
    expect(Claricle::Postsvg.to_eps_with_ledger(lossy_svg)[1].to_h).to eq(ledger.to_h)
  end

  it "aliases convert_with_ledger for the pre-0.2 method names" do
    expect(Claricle::Postsvg.convert_with_ledger(lossy_ps)[1].to_h)
      .to eq(Claricle::Postsvg.to_svg_with_ledger(lossy_ps)[1].to_h)
  end

  it "reports every operator the PostScript model could not type" do
    source = "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\nmystery other mystery"
    _svg, ledger = Claricle::Postsvg.to_svg_with_ledger(source)
    unhandled = ledger.entries.map(&:feature)

    expect(unhandled.tally).to eq("mystery" => 2, "other" => 1)
    expect(ledger.entries.map(&:detail).uniq).to eq(["unhandled operator"])
  end

  it "raises no error and reports no loss for an exact conversion" do
    expect(Claricle::Postsvg.to_svg(exact_ps, strict: true)).to eq(Claricle::Postsvg.to_svg(exact_ps))
    expect(Claricle::Postsvg.to_ps(exact_svg, strict: true)).to include("%%BoundingBox")
  end

  it "fails a strict conversion instead of returning lossy output" do
    expect { Claricle::Postsvg.to_svg(lossy_ps, strict: true) }
      .to raise_error(Claricle::Postsvg::LossError,
                      "strict mode: conversion recorded 2 losses (2 dropped, 0 approximated)")
  end

  it "carries the ledger that failed a strict conversion" do
    loss = nil
    begin
      Claricle::Postsvg.to_ps(lossy_svg, strict: true)
    rescue Claricle::Postsvg::LossError => e
      loss = e
    end

    expect(loss.ledger.entries.map(&:feature)).to eq(["rect rx/ry"])
    expect(loss.ledger).to be_a(Claricle::Postsvg::Ledger)
  end

  it "writes no file when a strict conversion fails" do
    input = File.join(Dir.tmpdir, "eikogram_postsvg_strict_input.ps")
    output = File.join(Dir.tmpdir, "eikogram_postsvg_strict_output.svg")
    File.write(input, lossy_ps)

    expect { Claricle::Postsvg.to_svg_file(input, output, strict: true) }
      .to raise_error(Claricle::Postsvg::LossError)
    expect(File.exist?(output)).to be(false)
  ensure
    FileUtils.rm_f(input)
  end

  it "keeps the report shape stable across both directions" do
    ps_report = JSON.parse(Claricle::Postsvg.to_svg_with_ledger(lossy_ps)[1].to_json)
    svg_report = JSON.parse(Claricle::Postsvg.to_ps_with_ledger(lossy_svg)[1].to_json)

    [ps_report, svg_report].each do |report|
      expect(report.keys).to eq(%w[entries summary])
      expect(report.fetch("summary").keys).to eq(%w[dropped approximated])
      expect(report.fetch("entries").first.keys)
        .to eq(%w[direction feature kind location detail])
    end
  end
end
