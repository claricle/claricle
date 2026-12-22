# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::Ledger do
  subject(:ledger) { described_class.new }

  let(:attributes) do
    { direction: :ps_to_svg, feature: "charpath", kind: :dropped,
      detail: "requires font metrics" }
  end
  let(:serialized_entry) do
    { "direction" => "ps_to_svg", "feature" => "charpath",
      "kind" => "dropped", "location" => "file",
      "detail" => "requires font metrics" }
  end
  let(:empty_summary) { { "dropped" => 0, "approximated" => 0 } }

  it "starts empty" do
    expect(ledger.entries).to eq([])
    expect(ledger).to be_empty
    expect(ledger.size).to eq(0)
    expect(ledger.to_h).to eq("entries" => [], "summary" => empty_summary)
  end

  it "keeps repeated entries in insertion order" do
    first = ledger.record(**attributes)
    second = ledger.record(**attributes, feature: "xyshow")
    third = ledger.record(**attributes)

    expect(ledger.entries).to eq([first, second, third])
  end

  it "returns frozen entry records" do
    entry = ledger.record(**attributes)

    expect(entry).to be_a(described_class::Entry)
    expect(entry).to be_frozen
    expect(entry.kind).to eq(:dropped)
    expect { entry.kind = :approximated }.to raise_error(FrozenError)
  end

  it "copies and freezes text fields without freezing the caller's strings" do
    direction = +"ps_to_svg"
    feature = +"charpath"
    location = +"element 3"
    detail = +"requires font metrics"
    entry = ledger.record(direction: direction, feature: feature, kind: :dropped,
                          location: location, detail: detail)
    [direction, feature, location, detail].each { |value| value.replace("changed") }

    expect(entry.to_h).to eq(serialized_entry.merge("location" => "element 3"))
    expect([entry.direction, entry.feature, entry.location, entry.detail]).to all(be_frozen)
  end

  it "scopes an entry to the whole file unless the site knows narrower" do
    expect(ledger.record(**attributes).location).to eq(described_class::FILE_LOCATION)
    expect(ledger.record(**attributes, location: "element 7").location).to eq("element 7")
  end

  it "exposes a frozen snapshot while allowing further appends" do
    first = ledger.record(**attributes)
    snapshot = ledger.entries
    second = ledger.record(**attributes)

    expect { snapshot.clear }.to raise_error(FrozenError)
    expect(snapshot).to eq([first])
    expect(ledger.entries).to eq([first, second])
    expect(ledger.size).to eq(2)
    expect(ledger).not_to be_empty
  end

  it "rejects invalid kinds without appending an entry" do
    expect do
      ledger.record(**attributes, kind: :ignored)
    end.to raise_error(ArgumentError,
                       "kind must be one of :dropped, :approximated")
    expect(ledger.entries).to be_empty
  end

  it "counts every kind, including the kinds that never occurred" do
    ledger.record(**attributes)
    ledger.record(**attributes)
    ledger.record(**attributes, kind: :approximated)

    expect(ledger.summary).to eq("dropped" => 2, "approximated" => 1)
    expect(ledger.summary_text).to eq("2 dropped, 1 approximated")
    expect(described_class.new.summary_text).to eq("0 dropped, 0 approximated")
  end

  it "serializes both kinds as plain hashes and safely loadable YAML" do
    ledger.record(**attributes)
    ledger.record(**attributes, kind: :approximated)
    expected = { "entries" => [serialized_entry,
                               serialized_entry.merge("kind" => "approximated")],
                 "summary" => { "dropped" => 1, "approximated" => 1 } }

    expect(ledger.to_h).to eq(expected)
    expect(YAML.safe_load(ledger.to_yaml)).to eq(expected)
  end

  it "serializes the same shape as JSON" do
    ledger.record(**attributes)

    expect(JSON.parse(ledger.to_json)).to eq(ledger.to_h)
  end

  it "prints one line per loss, naming the location only when it is narrow" do
    ledger.record(**attributes)
    ledger.record(**attributes, feature: "text", kind: :approximated,
                                location: "element 4", detail: "text stroke omitted")

    expect(ledger.to_text).to eq(
      "ps_to_svg dropped charpath: requires font metrics\n" \
      "ps_to_svg approximated text (element 4): text stroke omitted",
    )
    expect(described_class.new.to_text).to eq("")
  end

  it "produces byte-identical YAML for the same sequence of losses" do
    other = described_class.new
    [ledger, other].each do |collector|
      collector.record(**attributes)
      collector.record(**attributes, feature: "xyshow")
    end

    expect(ledger.to_yaml).to eq(other.to_yaml)
    expect(ledger.to_json).to eq(other.to_json)
  end

  it "does not expose its storage through serialization" do
    ledger.record(**attributes)
    hash = ledger.to_h
    hash.fetch("entries").first["kind"] = "changed"
    hash.fetch("entries").clear
    hash.fetch("summary")["dropped"] = 99

    expect(ledger.to_h).to eq("entries" => [serialized_entry],
                              "summary" => { "dropped" => 1, "approximated" => 0 })
  end
end
