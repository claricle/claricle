# frozen_string_literal: true

module Claricle
  module Cgmpdf
    # Raised when there is nothing to draw at all, such as a metafile with no
    # picture. A ConversionError, so it reaches the caller the way every
    # other failed conversion does.
    class Error < ConversionError; end

    # One thing the renderer did not draw. +code+ is one of:
    #
    # - +:unsupported_element+ -- an element this renderer does not draw
    #   or apply, such as APPEND TEXT or CELL ARRAY
    # - +:unsupported_attribute+ -- a supported element drawn without one
    #   of its attributes, such as a hatch interior drawn solid
    # - +:undecodable_element+ -- an element whose parameters do not match
    #   its data types
    # - +:malformed_metafile+ -- a fault in the element stream itself
    # - +:skipped_picture+ -- a picture after the first
    #
    # +element+ is the element name and +offset+ its byte offset, or nil when
    # the warning is not about one element.
    Warning = Data.define(:code, :element, :offset, :message)

    # The PDF bytes and the warnings, in stream order.
    Result = Data.define(:pdf, :warnings)
  end
end
