# frozen_string_literal: true

require "eikogram-emf"

require_relative "base"
require_relative "hub_convert"
require_relative "../models/inspection"
require_relative "../models/issue"
require_relative "../models/location"

module Claricle
  module Handlers
    # Reads Windows Metafiles through eikogram-emf's WMF parser
    # ({Eikogram::Emf::Wmf::Parser}) and converts them through the native hub
    # lane: WMF is a hub source-only format. Detection delegates to the same
    # Eikogram::Emf.detect_format probe the built-in detector uses, so the
    # handler's own probe agrees with it.
    class Wmf < Base
      include HubConvert

      formats :wmf

      # Matches ExtensionPoints::MAX_CONVERT_BYTES and the parser's own
      # Wmf::Binary::MAX_INPUT_BYTES. Kept local so requiring the handler
      # does not autoload the parser's codecs.
      SCAN_LIMIT = 200 * 1024 * 1024
      PARSE_ERROR_CODE = "wmf.parse_error"

      # METAHEADER.mtType: 1 = memory metafile, 2 = disk metafile.
      TYPE_NAMES = { 1 => "memory", 2 => "disk" }.freeze
      # METAHEADER.mtVersion: the Windows version the metafile targets.
      WINDOWS_VERSIONS = { 0x100 => "1.0", 0x300 => "3.0" }.freeze
      HEADER_SIZE_WORDS = 9

      detect { |header| wmf?(header) ? :wmf : nil }

      class << self
        private

        # Eikogram's detector enforces the bounds: at least four bytes for
        # the placeable key, eighteen for the standard METAHEADER, and the
        # EMF signature is checked first so an EMF is never reported WMF.
        def wmf?(header)
          ::Eikogram::Emf.detect_format(header) == :wmf
        rescue ::Eikogram::Emf::FormatError
          false
        end
      end

      def inspection(image)
        content = image.with_source { |source| bounded_read(source) }
        return too_large(image) if content.bytesize > SCAN_LIMIT

        InspectionMapper.report(image, content)
      end

      private

      def too_large(image)
        failed_inspection(image, code: PARSE_ERROR_CODE,
                                 message: "WMF input exceeds the #{SCAN_LIMIT}-byte inspect limit")
      end

      class InspectionMapper
        class << self
          def report(image, content)
            metafile = ::Eikogram::Emf::Wmf::Parser.call(content)
            readable(image, metafile)
          rescue ::Eikogram::Emf::Error => e
            failed(image, issue_for(e))
          end

          private

          def readable(image, metafile)
            header = metafile.header
            Models::Inspection.new(
              format: image.format.to_s,
              width: width(header),
              height: height(header),
              meta: metadata(header, metafile),
              parse_status: "ok"
            )
          end

          def width(header)
            placeable = header.placeable
            placeable && (placeable.right - placeable.left).to_f
          end

          def height(header)
            placeable = header.placeable
            placeable && (placeable.bottom - placeable.top).to_f
          end

          def metadata(header, metafile)
            base = header_metadata(header).merge(
              "record_count" => metafile.records.size,
              "record_types" => record_types(metafile.records),
              "error_count" => metafile.errors.size
            )
            placeable = header.placeable
            placeable ? base.merge("placeable" => placeable_metadata(placeable)) : base
          end

          def header_metadata(header)
            {
              "variant" => header.placeable ? "placeable" : "standard",
              "type" => header.type,
              "type_name" => type_name(header.type),
              "version" => format("0x%04X", header.version),
              "windows_version" => windows_version(header.version),
              "header_size_words" => HEADER_SIZE_WORDS,
              "size_words" => header.size_words
            }.merge(object_metadata(header))
          end

          def object_metadata(header)
            {
              "number_of_objects" => header.number_of_objects,
              "max_record_words" => header.max_record_words,
              "number_of_members" => header.number_of_members
            }
          end

          def type_name(type) = TYPE_NAMES.fetch(type) { type.to_s }

          def windows_version(version)
            WINDOWS_VERSIONS.fetch(version) { format("0x%04X", version) }
          end

          def placeable_metadata(placeable)
            {
              "left" => placeable.left,
              "top" => placeable.top,
              "right" => placeable.right,
              "bottom" => placeable.bottom,
              "inch" => placeable.inch,
              "handle" => placeable.handle,
              "checksum" => placeable.checksum
            }
          end

          # Sorted by record type name so the inventory is deterministic
          # whatever order the records appear in.
          def record_types(records)
            names = ::Eikogram::Emf::Model::Diagnostic.wmf_type_names
            counts = records.each_with_object(Hash.new(0)) do |record, result|
              result[record_type_name(record.type_id, names)] += 1
            end
            counts.sort.to_h
          end

          def record_type_name(type_id, names)
            return "META_EOF" if type_id.zero?

            names.fetch(type_id & 0xFF) { format("WMF_UNKNOWN(0x%04X)", type_id) }
          end

          def failed(image, issue)
            Models::Inspection.new(format: image.format.to_s, parse_status: "failed", issues: [issue])
          end

          def issue_for(error)
            Models::Issue.new(
              severity: "error", code: PARSE_ERROR_CODE,
              message: utf8(error.message), location: location_for(error)
            )
          end

          def location_for(error)
            offset = error.is_a?(::Eikogram::Emf::ParseError) ? error.offset : nil
            offset.nil? ? nil : Models::Location.new(byte_offset: offset)
          end

          def utf8(value)
            text = value.to_s.dup.force_encoding(Encoding::UTF_8)
            text.valid_encoding? ? text : text.scrub
          end
        end
      end
      private_constant :InspectionMapper, :SCAN_LIMIT, :PARSE_ERROR_CODE,
                       :TYPE_NAMES, :WINDOWS_VERSIONS, :HEADER_SIZE_WORDS
    end
  end
end
