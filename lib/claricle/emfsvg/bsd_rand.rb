# frozen_string_literal: true

module Claricle
  module Emfsvg
    # Replicates BSD rand() (macOS libc default) with default seed 1, which
    # libemf2svg relies on for clip-path IDs via get_id() → rand().
    #
    # The first call returns 16807, then 282475249, 1622650073, ... We pre-load
    # 5000 values from a generated table to keep the runtime trivial. If more
    # are needed, extend the table via `scripts/dump_rand.c`.
    #
    # Each render owns its own instance, so concurrent renders never share a
    # cursor; the loaded table is a frozen constant shared read-only.
    class BsdRand
      # GLOBAL READ-ONLY: where the table lives and the table itself --
      # deep-frozen, shared with every Ractor.
      SEQUENCE_PATH = Ractor.make_shareable(File.expand_path("bsd_rand_sequence.txt", __dir__))
      VALUES = Ractor.make_shareable(File.readlines(SEQUENCE_PATH, chomp: true).map(&:to_i))

      def initialize
        @values = VALUES
        reset
      end

      def next
        v = @values[@index]
        @index += 1
        v
      end

      def reset
        @index = 0
      end

      attr_reader :values
    end
  end
end
