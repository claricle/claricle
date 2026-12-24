# frozen_string_literal: true

# Writes binary CGM (ISO/IEC 8632-3) element by element, with the default
# precisions: 16-bit integers, indices and VDC, 8-bit colour indices and
# direct colour components, and 32-bit fixed-point reals. Used by
# spec/fixtures/cgm/generate.rb for the committed fixtures and by the specs
# for one-off metafiles.
class CgmBuilder
  LONG_FORM = 31

  def initialize
    @octets = "".b
  end

  def bytes = @octets.dup

  def element(element_class, identifier, data = "".b)
    data = data.b
    @octets << header((element_class << 12) | (identifier << 5), data.bytesize) << data
    @octets << "\0" if data.bytesize.odd?
    self
  end

  # The short form for fewer than 31 octets, else the long form with one
  # partition.
  def header(key, length)
    return [key | length].pack("n") if length < LONG_FORM

    [key | LONG_FORM, length].pack("nn")
  end

  # Parameter encodings.
  def self.string(text) = [text.bytesize].pack("C") + text.b
  def self.int(value) = [value].pack("s>")
  def self.enum(value) = int(value)
  def self.points(*pairs) = pairs.flatten.pack("s>*")
  def self.index_colour(index) = [index].pack("C")
  def self.direct_colour(red, green, blue) = [red, green, blue].pack("C3")

  # A 32-bit fixed-point real: a signed 16-bit whole part and a 16-bit
  # fraction.
  def self.real(value)
    whole = value.floor
    [whole, ((value - whole) * 65_536).round].pack("s>n")
  end

  # The frame every fixture shares: BEGIN METAFILE, METAFILE VERSION 1,
  # BEGIN PICTURE, the picture descriptor the block writes, BEGIN PICTURE
  # BODY, the body, END PICTURE and END METAFILE.
  def self.metafile(name, extent: nil, descriptor: nil, &body)
    builder = new
    builder.element(0, 1, string(name)).element(1, 1, int(1))
    builder.picture("picture", extent: extent, descriptor: descriptor, &body)
    builder.element(0, 2).bytes
  end

  def picture(name, extent: nil, descriptor: nil)
    element(0, 3, self.class.string(name))
    descriptor&.call(self)
    element(2, 6, self.class.points(*extent)) if extent
    element(0, 4)
    yield self if block_given?
    element(0, 5)
  end
end
