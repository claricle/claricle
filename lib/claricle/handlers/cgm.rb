# frozen_string_literal: true

require_relative "base"
require_relative "../compat"
require_relative "../detector"
require_relative "../models/inspection"
require_relative "../models/issue"
require_relative "../models/location"
require_relative "../models/report"

module Claricle
  # The CGM -> PDF converter. Declared beside the one handler that uses it,
  # so it is reachable however the registry was loaded, and loaded only on
  # the first CGM conversion, together with eikogram-cgm.
  autoload :Cgmpdf, "claricle/cgmpdf"

  module Handlers
    # Reads and converts CGM in both encodings: binary (ISO/IEC 8632-3) and
    # clear text (ISO/IEC 8632-4). The binary encoding converts to PDF through
    # Cgmpdf, in pure Ruby; SVG and PNG reuse that page when the registry has
    # a PDF engine for the requested target. Image#convert handles the other
    # native pairs.
    #
    # Binary detection is the handler's own probe, run after every built-in
    # one has declined: a binary metafile opens with BEGIN METAFILE (class 0,
    # id 1), and the standard puts METAFILE VERSION (class 1, id 1) right
    # after it. Wait for both headers so a short IO read cannot settle the
    # verdict on a stray 0x00 0x2N pair. Clear-text detection is the built-in
    # probe in the detector, shared with the conversion path.
    class Cgm < Base
      PROFILE = :"webcgm-2.1"
      formats :cgm
      profiles PROFILE
      convert_to :pdf

      BEGIN_METAFILE = 0x001
      METAFILE_VERSION = 0x081
      LONG_FORM = 31
      CONTINUATION = 0x8000
      PARTITION_LENGTH = 0x7FFF

      detect { |header| cgm_header?(header) ? :cgm : nil }

      class << self
        # Resolve on demand: the PDF engine can differ between Ractors.
        def convert_targets
          (super + (Registry.convert_targets_for(:pdf) & %i[svg png])).freeze
        end

        private

        def cgm_header?(header)
          ClearTextCgm.start?(header) || binary_metafile?(header)
        end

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

      def inspection(image)
        Compat.require_delegate("eikogram/cgm")

        InspectionMapper.report(image, bounded_content(image))
      end

      def conformance_report(image, profile: nil)
        Compat.require_delegate("eikogram/cgm")

        ConformanceMapper.report(image, bounded_content(image), profile: profile || PROFILE)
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

      # The document reader and the two small values both mappers need,
      # kept apart from the handler for the same reason `Metafile` keeps its
      # conformance mapper apart: the operations share a delegate and nothing
      # else.
      module Reader
        PARSE_ERROR_CODE = "cgm.parse_error"

        module_function

        def document(content)
          if ClearTextCgm.start?(content)
            ::Eikogram::Cgm.parse_cleartext(content)
          else
            ::Eikogram::Cgm.parse(content)
          end
        end

        # Binary CGM strings arrive ASCII-8BIT with any bytes the file
        # carried. Metadata has to be JSON-renderable UTF-8.
        def utf8(value)
          text = value.to_s.dup.force_encoding(Encoding::UTF_8)
          text.valid_encoding? ? text : text.scrub
        end

        def offset_location(offset)
          offset.nil? ? nil : Models::Location.new(byte_offset: offset)
        end
      end
      private_constant :Reader

      class InspectionMapper
        class << self
          def report(image, content)
            document = Reader.document(content)
            return failed_document(image, document) unless document.valid?

            readable(image, document)
          rescue ::Eikogram::Cgm::ClearTextError => e
            failed_parse(image, e)
          end

          private

          def failed_document(image, document)
            failed(image, document.errors.map { |error| issue_for(error) })
          end

          def failed_parse(image, error)
            failed(image, [issue_for(error)])
          end

          def failed(image, issues)
            Models::Inspection.new(format: image.format.to_s, parse_status: "failed",
                                   issues: issues)
          end

          def issue_for(error)
            Models::Issue.new(
              severity: "error", code: Reader::PARSE_ERROR_CODE,
              message: Reader.utf8(error.message),
              location: Reader.offset_location(error.offset)
            )
          end

          def readable(image, document)
            pictures = pictures(document)
            width, height = dimensions(pictures)
            Models::Inspection.new(
              format: image.format.to_s, width: width, height: height,
              meta: metadata(document, pictures), parse_status: "ok"
            )
          end

          # eikogram-cgm 0.1.4 raises NoMethodError from `Document#pictures`
          # when a BEGIN PICTURE has no END PICTURE after it, although such a
          # stream parses without an error. Report the rest of the metadata
          # rather than failing the inspection over the missing scan.
          def pictures(document)
            document.pictures
          rescue NoMethodError
            []
          end

          def dimensions(pictures)
            extent = pictures.first&.vdc_extent
            return [nil, nil] unless extent

            [span(extent.first_corner.x, extent.second_corner.x),
             span(extent.first_corner.y, extent.second_corner.y)]
          end

          def span(first, second) = (second - first).to_f

          def metadata(document, pictures)
            base = {
              "encoding" => document.encoding.to_s, "version" => document.version,
              "vdc_type" => document.vdc_type.to_s,
              "element_count" => document.elements.size, "picture_count" => pictures.size
            }
            base.merge(descriptor_metadata(document, pictures)).compact
          end

          def descriptor_metadata(document, pictures)
            {
              "picture_names" => picture_names(pictures),
              "vdc_extents" => vdc_extents(pictures),
              "font_list" => document.font_list.map { |font| Reader.utf8(font) },
              "character_coding_announcer" => document.character_coding_announcer&.to_s
            }
          end

          def picture_names(pictures)
            pictures.filter_map { |picture| picture.name && Reader.utf8(picture.name) }
          end

          def vdc_extents(pictures)
            pictures.filter_map(&:vdc_extent).map { |extent| extent_metadata(extent) }
          end

          def extent_metadata(extent)
            {
              "first_corner" => point_metadata(extent.first_corner),
              "second_corner" => point_metadata(extent.second_corner)
            }
          end

          def point_metadata(point)
            { "x" => number(point.x), "y" => number(point.y) }
          end

          def number(value) = value.is_a?(Rational) ? value.to_f : value
        end
      end
      private_constant :InspectionMapper

      class ConformanceMapper
        class << self
          def report(image, content, profile:)
            Models::Report.new(
              source_path: image.path, format: image.format.to_s,
              issues: issues_for(content), profile: profile.to_s,
              validator_version: ::Eikogram::Cgm::VERSION
            )
          end

          private

          def issues_for(content)
            document = Reader.document(content)
            ::Eikogram::Cgm.validate(document).diagnostics.map { |diagnostic| issue_for(diagnostic) }
          rescue ::Eikogram::Cgm::ClearTextError => e
            [parse_issue_for(e)]
          end

          def issue_for(diagnostic)
            Models::Issue.new(
              severity: diagnostic.severity.to_s, code: diagnostic.requirement_id,
              message: diagnostic.message.to_s, location: location_for(diagnostic.location)
            )
          end

          def parse_issue_for(error)
            Models::Issue.new(
              severity: "error", code: Reader::PARSE_ERROR_CODE,
              message: Reader.utf8(error.message),
              location: Reader.offset_location(error.offset)
            )
          end

          def location_for(location)
            return if location.nil?

            offset = location.byte_offset
            length = location.byte_length
            return if offset.nil? && length.nil?

            Models::Location.new(byte_offset: offset, byte_length: length)
          end
        end
      end
      private_constant :ConformanceMapper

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
        Compat.require_delegate("eikogram/cgm")
        Cgmpdf.to_pdf(drawable_content(content))
      rescue ConversionError
        raise
      rescue StandardError => e
        raise ConversionError, "#{e.class}: #{e.message}"
      end

      # Cgmpdf draws binary metafiles; a clear-text metafile is parsed by
      # eikogram-cgm and its canonical binary framing handed to the renderer.
      def drawable_content(content)
        return content unless ClearTextCgm.start?(content)

        ::Eikogram::Cgm.parse_cleartext(content).to_binary
      end
    end
  end
end
