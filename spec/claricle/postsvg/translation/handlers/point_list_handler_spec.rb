# frozen_string_literal: true

require "spec_helper"

RSpec.describe "polygon and polyline point lists" do # rubocop:disable RSpec/DescribeClass
  def svg(element, points)
    %(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><#{element} points="#{points}"/></svg>)
  end

  %w[polyline polygon].product(["1,2 3", "1,2 invalid 3"], %i[to_ps to_ps_with_ledger])
    .each do |element, points, entry|
    it "raises a TranslationError through #{entry} for #{element} points=#{points.inspect}" do
      expect { Claricle::Postsvg.public_send(entry, svg(element, points)) }
        .to raise_error(Claricle::Postsvg::TranslationError, /odd number of coordinates/) { |e|
          expect(e.element_name).to eq(element)
        }
    end
  end

  %w[polyline polygon].each do |element|
    it "still converts an even #{element} point list" do
      expect(Claricle::Postsvg.to_ps(svg(element, "1,2 3,4 5,6"))).to include("%!PS")
    end
  end
end
