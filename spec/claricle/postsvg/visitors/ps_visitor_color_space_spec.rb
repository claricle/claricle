# frozen_string_literal: true

require "spec_helper"

RSpec.describe Claricle::Postsvg::Visitors::PsVisitor do
  # Stands in for an operator a newer postscript release registers.
  let(:operator_class) { Struct.new(:keyword) }
  let(:visitor) { described_class.new(builder: Claricle::Postsvg::SvgBuilder.new) }

  it "falls back to the unhandled-operator ledger entry for a visitor method that does not exist" do
    visitor.dispatch(:visit_futureop, operator_class.new("futureop"), nil)

    expect(visitor.ledger.entries.map { |e| [e.feature, e.kind, e.detail] })
      .to eq([["futureop", :dropped, "unhandled operator"]])
  end
end
