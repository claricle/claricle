# frozen_string_literal: true

require_relative "base"

module Claricle
  # The CGM -> PDF converter. Declared beside the one handler that uses it,
  # so it is reachable however the registry was loaded, and loaded only on
  # the first CGM conversion, together with eikogram-cgm.
  autoload :Cgmpdf, "claricle/cgmpdf"

  module Handlers
    # Converts a binary CGM (ISO/IEC 8632-3) to PDF through Cgmpdf, in pure
    # Ruby, so the pair works without the native hub library. Every other
    # target the native hub lane implements ({Claricle::HubConversion}) is
    # routed there by Image#convert, which only reaches this handler for the
    # declared PDF target or for a pair nothing implements. CGM has no
    # inspection or conformance implementation yet, so `capabilities`
    # reports convert alone.
    #
    # Detection is the handler's own probe, run after every built-in one has
    # declined: a binary metafile opens with BEGIN METAFILE (class 0, id 1),
    # and the standard puts METAFILE VERSION (class 1, id 1) right after it.
    # Both headers are checked when the first element ends inside the
    # header bytes, so a stray 0x00 0x2N pair is not taken for a CGM.
    class Cgm < Base
      formats :cgm
      convert_to :pdf

      BEGIN_METAFILE = 0x001
      METAFILE_VERSION = 0x081
      LONG_FORM = 31

      detect { |header| binary_metafile?(header) ? :cgm : nil }

      class << self
        private

        def binary_metafile?(header)
          return false unless header.bytesize >= 2 && element_key(header, 0) == BEGIN_METAFILE

          following = next_element_offset(header)
          following.nil? || following + 2 > header.bytesize ||
            element_key(header, following) == METAFILE_VERSION
        end

        # Class and identifier together: the top eleven bits of the word.
        def element_key(header, offset) = header.byteslice(offset, 2).unpack1("n") >> 5

        # Where the second element starts, or nil for a long-form first
        # element, whose length is not worth chasing here.
        def next_element_offset(header)
          length = header.byteslice(0, 2).unpack1("n") & 0x1F
          return nil if length == LONG_FORM

          2 + length + (length.odd? ? 1 : 0)
        end
      end

      def convert(image, to:)
        raise UnsupportedFormat.new(image.format, :convert, target: to) unless self.class.convert_targets.include?(to)

        result = render(bounded_content(image))
        Models::Conversion.new(
          source_path: image.path, source_format: image.format.to_s, target_format: to.to_s,
          lossiness: result.warnings.empty? ? "unknown" : "lossy", content: result.pdf
        )
      end

      private

      # What the format gems raise on input is not ours to enumerate, so it
      # reaches the caller as a ConversionError like every other converter's.
      def render(content)
        Cgmpdf.to_pdf(content)
      rescue ConversionError
        raise
      rescue StandardError => e
        raise ConversionError, "#{e.class}: #{e.message}"
      end
    end
  end
end
