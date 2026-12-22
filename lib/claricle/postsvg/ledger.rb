# frozen_string_literal: true

require "json"
require "yaml"

module Claricle
  module Postsvg
    # Append-only loss records in execution order, including repeated losses.
    # Serialization uses plain strings, arrays and hashes for portable diffs.
    #
    # Each entry names the construct that could not be represented
    # (+feature+), what happened to it (+kind+), where the loss applies
    # (+location+) and one sentence of detail. Neither the PostScript nor
    # the SVG model carries source positions, so an entry reports the
    # scope its recording site knows: the whole input file, or the element
    # the SVG -> PS translation is visiting.
    class Ledger
      # Location of a loss that applies to the whole input document.
      FILE_LOCATION = "file"

      # The roadmap taxonomy of losses: a construct is either represented
      # approximately or not represented at all.
      KINDS = %i[dropped approximated].freeze

      Entry = Struct.new(:direction, :feature, :kind, :location, :detail,
                         keyword_init: true) do
        def initialize(direction:, feature:, kind:, detail:,
                       location: Ledger::FILE_LOCATION)
          unless KINDS.include?(kind)
            raise ArgumentError,
                  "kind must be one of #{KINDS.map(&:inspect).join(', ')}"
          end

          super(direction: direction.to_s.dup.freeze,
                feature: feature.to_s.dup.freeze,
                kind: kind,
                location: location.to_s.dup.freeze,
                detail: detail.to_s.dup.freeze)
          freeze
        end

        def to_h
          { "direction" => direction, "feature" => feature,
            "kind" => kind.to_s, "location" => location,
            "detail" => detail }
        end
      end

      def initialize
        @entries = []
      end

      def record(direction:, feature:, kind:, detail:,
                 location: FILE_LOCATION)
        entry = Entry.new(direction: direction, feature: feature,
                          kind: kind, location: location, detail: detail)
        @entries << entry
        entry
      end

      # A frozen snapshot prevents callers from removing or reordering records.
      def entries
        @entries.dup.freeze
      end

      def size
        @entries.size
      end

      def empty?
        @entries.empty?
      end

      # Loss count per kind. Every kind is always present, so the shape
      # does not depend on which kinds a conversion recorded.
      def summary
        counts = KINDS.to_h { |kind| [kind.to_s, 0] }
        @entries.each { |entry| counts[entry.kind.to_s] += 1 }
        counts
      end

      # The same counts as one sentence, for error messages and logs.
      def summary_text
        summary.map { |kind, count| "#{count} #{kind}" }.join(", ")
      end

      def to_h
        { "entries" => @entries.map(&:to_h), "summary" => summary }
      end

      def to_yaml
        YAML.dump(to_h)
      end

      def to_json(*_args)
        JSON.generate(to_h)
      end

      # One line per loss, in execution order. The location is stated only
      # when it is narrower than the whole file.
      def to_text
        @entries.map do |entry|
          location = entry.location == FILE_LOCATION ? "" : " (#{entry.location})"
          "#{entry.direction} #{entry.kind} #{entry.feature}#{location}: " \
            "#{entry.detail}"
        end.join("\n")
      end
    end
  end
end
