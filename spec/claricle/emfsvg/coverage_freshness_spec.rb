# frozen_string_literal: true

require "spec_helper"

# The committed record counters must match the pinned parity corpus. They
# drift when a handler is added or removed, or when the corpus pin moves.
RSpec.describe "docs/coverage/emf_records.json" do
  let(:committed_path) { File.expand_path("../../../#{Claricle::Emfsvg::Coverage::REPORT_PATH}", __dir__) }

  it "matches the report regenerated from the pinned corpus" do
    skip "corpus not configured (EMF_FIXTURE_ROOT unset)" unless ENV.key?("EMF_FIXTURE_ROOT")

    paths = Claricle::Emfsvg::SpecSupport::ParityCorpus.new.source_paths
    regenerated = Claricle::Emfsvg::Coverage.render_files(paths)

    expect(File.read(committed_path)).to eq(regenerated),
                                         "#{Claricle::Emfsvg::Coverage::REPORT_PATH} is stale: run rake coverage:report"
  end
end
