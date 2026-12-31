# frozen_string_literal: true

require "spec_helper"
require "yaml"

RSpec.describe "SVG to EMF lossiness ledger" do
  let(:path) { File.expand_path("../../../../data/ledger/svg_to_emf.yml", __dir__) }
  let(:ledger) { YAML.safe_load_file(path) }
  let(:elements) { Claricle::Emfsvg::Svg::Elements }
  let(:handlers) { Claricle::Emfsvg::Translation::EmfRenderer::DEFAULT_HANDLERS }
  let(:keys) do
    # Loading into a hash would silently overwrite duplicate YAML keys.
    Psych.parse_file(path).root.children.each_slice(2).map { |key, _entry| key.value }
  end

  let(:attributes) do
    node = Hash.new { |attributes, key| attributes[key] = nil }
    elements::Stylable.parse_style(node)
    node.keys + %w[style transform x y dx dy font-family font-size font-style font-weight text-anchor]
  end

  def cover_handlers(table)
    # DefsHandler consumes Pattern directly, outside the dispatch table.
    classes = table.keys | [elements::Pattern]
    match_array(classes.map { |klass| klass.name.delete_prefix("#{elements}::") } + attributes)
  end

  it "lists every default handler input and attribute exactly once with no stale entries" do
    expect(handlers).not_to be_empty
    expect(keys).to cover_handlers(handlers)
  end

  it "covers every element registered by the SVG parser" do
    registered = Claricle::Emfsvg::Svg::Element::BUILTIN_REGISTRY.values
    expect(keys).to include(*registered.map { |klass| klass.name.delete_prefix("#{elements}::") })
  end

  it "rejects a new handler registration without a ledger entry" do
    extended = handlers.merge(Claricle::Emfsvg::Svg::OpenElement => handlers.fetch(elements::Group))
    expect(keys).not_to cover_handlers(extended)
  end

  it "marks path flattening and arc conversion as approximated" do
    expect(ledger.fetch("Path")).to include("status" => "approximated")
  end

  it "records partial style support for canonical BitBlt path fills" do
    expect(ledger.fetch("style")).to include(
      "status" => "approximated",
      "target" => "CreateBrushIndirect, SelectObject, BitBlt"
    )
  end

  it "records valid EMF targets, a status and a reason for every entry" do
    records = Eikogram::Emf::Emr::Binary::Records.constants(false).map(&:to_s)
    aggregate_failures do
      ledger.each do |name, entry|
        expect(entry).to match(
          "target" => match(/\S/),
          "status" => match(/\A(?:lossless|approximated|dropped)\z/),
          "note" => match(/\S/)
        ), "Invalid ledger entry for #{name}: #{entry.inspect}"
        targets = entry.fetch("target").split(", ")
        allowed = entry["status"] == "dropped" ? ["none"] : records
        expect(targets - allowed).to be_empty, "Unknown EMF target for #{name}: #{targets - allowed}"
      end
    end
  end
end
