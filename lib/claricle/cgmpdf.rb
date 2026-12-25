# frozen_string_literal: true

module Claricle
  # CGM in, PDF out. Draws the first picture of a binary metafile
  # (ISO/IEC 8632-3) onto one PDF page: geometry, paint and text,
  # with the VDC extent as the page box. Everything else the metafile holds
  # is skipped and recorded as a typed {Warning} on the {Result}, never
  # raised.
  #
  # A converter in the hub, like Emfsvg and Postsvg: it reads the metafile
  # with eikogram-cgm and writes the page with eikogram-pdf, and neither
  # format gem knows about the other.
  module Cgmpdf
    autoload :Error, "claricle/cgmpdf/result"
    autoload :Result, "claricle/cgmpdf/result"
    autoload :Warning, "claricle/cgmpdf/result"
    autoload :Arcs, "claricle/cgmpdf/arcs"
    autoload :Attributes, "claricle/cgmpdf/attributes"
    autoload :Frame, "claricle/cgmpdf/frame"
    autoload :Geometry, "claricle/cgmpdf/geometry"
    autoload :Interpreter, "claricle/cgmpdf/interpreter"
    autoload :MetafileDescriptor, "claricle/cgmpdf/metafile_descriptor"
    autoload :Numbers, "claricle/cgmpdf/numbers"
    autoload :Painter, "claricle/cgmpdf/painter"
    autoload :Palette, "claricle/cgmpdf/palette"
    autoload :Path, "claricle/cgmpdf/path"
    autoload :Primitives, "claricle/cgmpdf/primitives"
    autoload :RawReader, "claricle/cgmpdf/raw_reader"
    autoload :Renderer, "claricle/cgmpdf/renderer"
    autoload :Text, "claricle/cgmpdf/text"

    # The public surface is `to_pdf`, `Result`, `Warning` and `Error`; the
    # pieces of the renderer are free to change.
    private_constant :Arcs, :Attributes, :Frame, :Geometry, :Interpreter, :MetafileDescriptor,
                     :Numbers, :Painter, :Palette, :Path, :Primitives, :RawReader, :Renderer, :Text

    # Binary metafile octets in, a {Result} out: the PDF bytes and the
    # warnings for what was not drawn. The same octets always give the same
    # bytes.
    def self.to_pdf(octets)
      Renderer.new(octets).render
    end
  end
end
