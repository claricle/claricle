# frozen_string_literal: true

require "claricle/emfsvg"

%w[
  canonical_cosmetic_dash_conversion
  canonical_path_conversion
  closed_filled_path_helpers
  cosmetic_dash_parity_helpers
  drawing_hint_helpers
  elliptical_arc_fallback
  emfsvg_fixture_mutations
  emfsvg_output_inputs
  filled_curve_path_action_helpers
  font_qualification_fixture
  golden_regeneration
  parity_inventory_fixture
  golden_regeneration_fixture
  golden_regeneration_subprocess
  legacy_header_helpers
  orphan_path_helpers
  parity_comparison
  parity_corpus
  polybezier_path_helpers
  quirk_normalization
  runtime_helpers
  runtime_isolation_fixture
  svg_coordinate_scaling_helpers
  svg_matcher
  text_alignment_helpers
  text_state_reuse_helpers
  unused_clip_definition_helpers
].each { |name| require_relative name }

module Claricle
  module Emfsvg
    module SpecSupport
      # Fixture lookup for the absorbed emfsvg specs. Their fixture corpus
      # lives in claricle's spec/fixtures (the same layout it had in the
      # eikogram-emfsvg repository).
      module FixturePath
        module_function

        def fixtures_root
          File.expand_path("../fixtures", __dir__)
        end

        def fixture(*parts)
          File.join(fixtures_root, *parts)
        end

        def read_fixture(*parts)
          File.read(fixture(*parts), mode: "rb")
        end
      end
    end
  end
end
