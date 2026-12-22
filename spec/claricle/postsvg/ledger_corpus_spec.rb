# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/postsvg_ledger"

RSpec.describe LedgerCorpus do
  it "matches the pinned report for every corpus fixture" do
    expect(described_class.generate.b).to eq(File.binread(described_class::REPORT))
  end
end
