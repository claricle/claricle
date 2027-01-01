# frozen_string_literal: true

require "eikogram/svg"

module Claricle
  # The Vectory::ImageResize algorithm now lives in
  # Eikogram::Svg::ImageResize; this alias keeps the Claricle name for it.
  ImageResize = Eikogram::Svg::ImageResize
end
