# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Postsvg library layout" do # rubocop:disable RSpec/DescribeClass
  let(:lib) { File.expand_path("../../../lib", __dir__) }

  it "ships the converter under claricle/postsvg and its entry point" do
    expect(File).to exist(File.join(lib, "claricle/postsvg.rb"))
    expect(Dir.glob("claricle/postsvg/**/*.rb", base: lib)).not_to be_empty
    expect(Dir.glob("eikogram/**/*.rb", base: lib)).to be_empty
  end

  it "defines Coverage once, under Claricle::Postsvg" do
    definitions = Dir.glob("claricle/postsvg/**/coverage.rb", base: lib)

    expect(definitions).to eq(["claricle/postsvg/coverage.rb"])
    expect(Claricle::Postsvg::Coverage).to be_a(Module)
    expect(Claricle::Emfsvg::Coverage).not_to equal(Claricle::Postsvg::Coverage)
  end
end
