# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Device / page operator handlers. In a single-page SVG render
        # these are largely no-ops; they exist so programs that end
        # with +showpage+ parse cleanly.
        module Device
          # SVG output is one canvas, so the first +showpage+ costs nothing
          # and every later one merges a page into it.
          def visit_showpage(_op, _ctx)
            @showpage_count = (@showpage_count || 0) + 1
            return if @showpage_count == 1

            @ledger.record(direction: :ps_to_svg, feature: "showpage",
                           kind: :dropped,
                           detail: "SVG output is single-page; content after " \
                                   "the first showpage joins the same canvas")
          end

          def visit_copypage(_op, _ctx); end

          def visit_nulldevice(_op, _ctx); end
        end
      end
    end
  end
end
