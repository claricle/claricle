# frozen_string_literal: true

require_relative "cgm_builder"

# Builds the WebCGM 2.1 binary fixtures the CGM conformance specs judge.
# The bytes are written octet by octet with the same independent CgmBuilder
# the other CGM fixtures use, so the profile is tested against a second
# reading of the standard rather than against our own parser.
module WebCgmFixture
  DESCRIPTION = "ProfileId:WebCGM ProfileEd:2.1 ColourClass:colour"

  module_function

  # A conforming WebCGM 2.1 metafile: one picture, direct colour, a red
  # polyline.
  def valid
    builder = CgmBuilder.new
    metafile_descriptors(builder)
    picture_descriptors(builder)
    builder.element(2, 2, CgmBuilder.enum(1))
    builder.element(5, 4, CgmBuilder.direct_colour(255, 0, 0))
    builder.element(4, 1, CgmBuilder.points([1, 1], [10, 10]))
    builder.element(0, 5)
    builder.element(0, 2)
    builder.bytes
  end

  # BEGIN METAFILE, METAFILE VERSION and END METAFILE: detected as CGM,
  # parses cleanly, and violates the profile's required descriptors.
  def invalid
    CgmBuilder.new.element(0, 1, CgmBuilder.string("m"))
              .element(1, 1, CgmBuilder.int(1))
              .element(0, 2).bytes
  end

  def metafile_descriptors(builder)
    builder.element(0, 1, CgmBuilder.string("webcgm"))
    builder.element(1, 1, CgmBuilder.int(1))
    builder.element(1, 2, CgmBuilder.string(DESCRIPTION))
    builder.element(1, 11, CgmBuilder.string("DRAWINGPLUS"))
    builder.element(1, 15, CgmBuilder.int(1))
  end

  def picture_descriptors(builder)
    builder.element(0, 3, CgmBuilder.string("P"))
    builder.element(2, 1, CgmBuilder.enum(1) + CgmBuilder.real(1))
    builder.element(2, 6, CgmBuilder.points(0, 0, 100, 100))
    builder.element(0, 4)
  end
end
