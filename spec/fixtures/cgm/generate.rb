# frozen_string_literal: true

# Regenerates the binary CGM fixtures in this directory:
#
#   bundle exec ruby spec/fixtures/cgm/generate.rb
#
# README.adoc says what each one draws and what the specs expect from it.

require_relative "../../support/cgm_builder"

B = CgmBuilder
DIRECT_MODE = ->(builder) { builder.element(2, 2, B.enum(1)) }

FIXTURES = {
  # Indexed colour: COLOUR TABLE puts red at index 2; a 2-unit scaled
  # polyline and a default-width one.
  "lines.cgm" => B.metafile("lines", extent: [[0, 0], [200, 100]]) do |cgm|
    cgm.element(5, 34, B.index_colour(2) + B.direct_colour(255, 0, 0))
    cgm.element(5, 4, B.index_colour(2))
    cgm.element(5, 3, B.real(2))
    cgm.element(4, 1, B.points([10, 10], [190, 10], [190, 90]))
    cgm.element(5, 4, B.index_colour(1))
    cgm.element(5, 3, B.real(1))
    cgm.element(4, 1, B.points([10, 90], [100, 50]))
  end,

  # Direct colour: a solid blue triangle, a solid rectangle with a visible
  # 3-unit green edge, and a hollow polygon set of two squares.
  "polygons.cgm" => B.metafile("polygons", extent: [[0, 0], [300, 150]], descriptor: DIRECT_MODE) do |cgm|
    cgm.element(5, 22, B.enum(1))
    cgm.element(5, 23, B.direct_colour(0, 0, 255))
    cgm.element(4, 7, B.points([10, 10], [140, 10], [75, 140]))
    cgm.element(5, 30, B.enum(1))
    cgm.element(5, 29, B.direct_colour(0, 255, 0))
    cgm.element(5, 28, B.real(3))
    cgm.element(5, 23, B.direct_colour(255, 255, 0))
    cgm.element(4, 11, B.points([160, 20], [290, 130]))
    cgm.element(5, 30, B.enum(0))
    cgm.element(5, 22, B.enum(0))
    cgm.element(5, 23, B.direct_colour(255, 0, 0))
    cgm.element(4, 8, B.points([170, 30]) + B.enum(1) + B.points([200, 30]) + B.enum(1) +
                      B.points([200, 60]) + B.enum(1) + B.points([170, 60]) + B.enum(3) +
                      B.points([210, 30]) + B.enum(1) + B.points([240, 30]) + B.enum(1) +
                      B.points([240, 60]) + B.enum(1) + B.points([210, 60]) + B.enum(3))
  end,

  # A solid green circle (indexed colour 3), and an empty-interior circle
  # with a visible black edge.
  "circles.cgm" => B.metafile("circles", extent: [[0, 0], [400, 200]]) do |cgm|
    cgm.element(5, 34, B.index_colour(3) + B.direct_colour(0, 255, 0))
    cgm.element(5, 22, B.enum(1))
    cgm.element(5, 23, B.index_colour(3))
    cgm.element(4, 12, B.points([100, 100]) + B.int(80))
    cgm.element(5, 22, B.enum(4))
    cgm.element(5, 30, B.enum(1))
    cgm.element(5, 29, B.index_colour(1))
    cgm.element(4, 12, B.points([300, 100]) + B.int(50))
  end,

  # Two red labels in Courier Bold, centred on their anchors. The second
  # fits into a box half the width of its natural advance.
  "text.cgm" => B.new.element(0, 1, B.string("text")).element(1, 1, B.int(1)).element(
    1, 13, B.string("Helvetica") + B.string("Courier Bold")
  ).picture("labels", extent: [[0, 0], [200, 100]], descriptor: DIRECT_MODE) do |cgm|
    cgm.element(5, 10, B.int(2))
    cgm.element(5, 14, B.direct_colour(255, 0, 0))
    cgm.element(5, 15, B.int(20))
    cgm.element(5, 18, B.enum(2) + B.enum(4) + B.real(0) + B.real(0))
    cgm.element(4, 4, B.points([100, 70]) + B.enum(1) + B.string("Label"))
    cgm.element(4, 5, B.points([30, 15], [100, 20]) + B.enum(1) + B.string("Small"))
  end.element(0, 2).bytes,

  # The ellipse, every version 1 arc, a disjoint polyline, a label,
  # a hatch interior and a second picture.
  "arcs.cgm" => B.new.element(0, 1, B.string("arcs")).element(1, 1, B.int(1)).picture(
    "arcs", extent: [[0, 0], [400, 300]], descriptor: DIRECT_MODE
  ) do |cgm|
    cgm.element(5, 22, B.enum(1))
    cgm.element(5, 23, B.direct_colour(255, 128, 0))
    cgm.element(4, 17, B.points([80, 240], [140, 240], [80, 270]))
    cgm.element(4, 13, B.points([160, 200], [200, 240], [240, 200]))
    cgm.element(4, 15, B.points([320, 220]) + B.points([1, 0], [0, 1]) + B.int(40))
    cgm.element(4, 16, B.points([80, 120]) + B.points([1, 0], [0, 1]) + B.int(50) + B.enum(0))
    cgm.element(4, 14, B.points([160, 100], [200, 140], [240, 100]) + B.enum(1))
    cgm.element(4, 18, B.points([320, 120], [370, 120], [320, 150]) + B.points([1, 0], [-1, 0]))
    cgm.element(4, 19, B.points([80, 40], [130, 40], [80, 60]) + B.points([0, 1], [0, -1]) + B.enum(1))
    cgm.element(4, 2, B.points([200, 20], [260, 20], [200, 50], [260, 50]))
    cgm.element(4, 4, B.points([300, 30]) + B.enum(1) + B.string("label"))
    cgm.element(5, 22, B.enum(3))
    cgm.element(4, 11, B.points([300, 60], [380, 90]))
  end.picture("second", extent: [[0, 0], [10, 10]]).element(0, 2).bytes
}.freeze

FIXTURES.each { |name, octets| File.binwrite(File.join(__dir__, name), octets) }
