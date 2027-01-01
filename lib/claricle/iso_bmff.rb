# frozen_string_literal: true

module Claricle
  # The ISO Base Media File Format (ISO/IEC 14496-12) `ftyp` box header,
  # shared by the AVIF, HEIC and JPEG XL container detectors. The box is
  # small and sits at a known offset, so detection reads only the bounded
  # header and never trusts a declared size past the bytes it was given.
  module IsoBmff
    FTYP = "ftyp".b.freeze
    # size (4) + type (4) + major brand (4) + minor version (4): the
    # shortest well-formed `ftyp` box.
    MIN_FTYP_BYTES = 16

    module_function

    # The major brand followed by the compatible brands of a complete,
    # well-formed `ftyp` box at `offset` bytes into `header`, or nil when
    # the box is absent, truncated or malformed.
    #
    # A `ftyp` box's declared size must fit inside `header` and be the box
    # header plus whole 4-byte brand slots: anything else is a malformed
    # box, not a format.
    def ftyp_brands(header, offset: 0)
      size = ftyp_size(header, offset)
      return nil unless size

      [header.byteslice(offset + 8, 4), *brands(header, offset + 16, offset + size)]
    end

    # Whether the major or any compatible brand is one of `accepted`.
    def brand?(header, accepted, offset: 0)
      brands = ftyp_brands(header, offset: offset)
      brands ? brands.any? { |brand| accepted.include?(brand) } : false
    end

    def ftyp_size(header, offset)
      return nil unless header.bytesize >= offset + MIN_FTYP_BYTES

      size = header.unpack1("N", offset: offset)
      valid_box?(header, offset, size) ? size : nil
    end

    def valid_box?(header, offset, size)
      size >= MIN_FTYP_BYTES && offset + size <= header.bytesize &&
        ((size - MIN_FTYP_BYTES) % 4).zero? &&
        header.byteslice(offset + 4, 4) == FTYP
    end

    def brands(header, position, limit)
      result = []
      while position < limit
        result << header.byteslice(position, 4)
        position += 4
      end
      result
    end
    private_class_method :ftyp_size, :valid_box?, :brands
  end

  private_constant :IsoBmff
end
