# frozen_string_literal: true

require "claricle/postsvg"
require "canon/rspec_matchers"

Dir[File.expand_path("fuzz/*.rb", __dir__)].sort.each { |file| require file }
%w[
  postsvg_fuzz
  round_trip/harness
  round_trip/native_parser
  round_trip/normalizer
  round_trip/svg_summary
].each { |name| require_relative name }

# Configure Canon for spec-friendly XML matching
Canon::Config.instance.xml.match.profile = :spec_friendly

# Test helpers shared by all example groups.
module PostsvgSpecHelpers
  def fixture_path(filename)
    File.join(File.expand_path("../fixtures", __dir__), filename)
  end

  def read_fixture(filename)
    File.read(fixture_path(filename))
  end
end

RSpec.configure do |config|
  config.include PostsvgSpecHelpers
end
