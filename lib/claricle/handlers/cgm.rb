# frozen_string_literal: true

require_relative "base"

module Claricle
  # The CGM -> PDF converter. Declared beside the one handler that uses it,
  # so it is reachable however the registry was loaded, and loaded only on
  # the first CGM conversion, together with eikogram-cgm.
  autoload :Cgmpdf, "claricle/cgmpdf"

  module Handlers
    # Converts a binary CGM (ISO/IEC 8632-3) to PDF through Cgmpdf, in pure
    # Ruby. SVG and PNG reuse that page when the registry has a PDF engine
    # for the requested target. Image#convert handles the other native pairs.
    #
    # Detection is the handler's own probe, run after every built-in one has
    # declined: a binary metafile opens with BEGIN METAFILE (class 0, id 1),
    # and the standard puts METAFILE VERSION (class 1, id 1) right after it.
    # Wait for both headers so a short IO read cannot settle the verdict
    # on a stray 0x00 0x2N pair.
    class Cgm < Base
      formats :cgm
      convert_to :pdf

      BEGIN_METAFILE = 0x001
      METAFILE_VERSION = 0x081
      LONG_FORM = 31
      CONTINUATION = 0x8000
      PARTITION_LENGTH = 0x7FFF

      detect { |header| binary_metafile?(header) ? :cgm : nil }

      class << self
        # Resolve on demand: the PDF engine can differ between Ractors.
        def convert_targets
          (super + (Registry.convert_targets_for(:pdf) & %i[svg png])).freeze
        end

        private

        def binary_metafile?(header)
          return false unless header.bytesize >= 2 && element_key(header, 0) == BEGIN_METAFILE

          following = next_element_offset(header)
          following && following + 2 <= header.bytesize && element_key(header, following) == METAFILE_VERSION
        end

        # Class and identifier together: the top eleven bits of the word.
        def element_key(header, offset) = header.unpack1("n", offset: offset) >> 5

        # Each long-form partition has a length word and its own pad byte
        # for odd lengths. Only walk words inside the detector's prefix.
        def next_element_offset(header)
          length = header.getbyte(1) & 0x1F
          return 2 + padded(length) unless length == LONG_FORM

          offset = 2
          while offset + 2 <= header.bytesize
            word = header.unpack1("n", offset: offset)
            offset += 2 + padded(word & PARTITION_LENGTH)
            return offset if word.nobits?(CONTINUATION)
          end
        end

        def padded(length) = length + (length.odd? ? 1 : 0)
      end

      def convert(image, to:)
        raise UnsupportedFormat.new(image.format, :convert, target: to) unless self.class.convert_targets.include?(to)

        result = render(bounded_content(image))
        content, loss = output(result, to)
        Models::Conversion.new(
          source_path: image.path, source_format: image.format.to_s, target_format: to.to_s,
          lossiness: loss, content: content
        )
      end

      private

      # Preserve losses from either step. A clean CGM render still carries
      # no positive claim that every feature survived.
      def output(result, target)
        lossy = !result.warnings.empty?
        return [result.pdf, lossy ? "lossy" : "unknown"] if target == :pdf

        converted = Image.from_content(result.pdf, format: :pdf).convert(to: target)
        [converted.content, lossy || converted.lossiness == "lossy" ? "lossy" : "unknown"]
      end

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
