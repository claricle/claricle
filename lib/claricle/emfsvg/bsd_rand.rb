# frozen_string_literal: true

module Claricle
  module Emfsvg
    # Replicates BSD rand() (macOS libc default) with default seed 1, which
    # libemf2svg relies on for clip-path IDs via get_id() → rand().
    #
    # The first call returns 16807, then 282475249, 1622650073, ... We pre-load
    # 5000 values from a generated table to keep the runtime trivial. If more
    # are needed, extend the table via `scripts/dump_rand.c`.
    class BsdRand
      SEQUENCE_PATH = File.expand_path("bsd_rand_sequence.txt", __dir__).freeze

      # GLOBAL READ-ONLY: the sequence, read once, deep-frozen and shared with
      # every Ractor.
      VALUES = Ractor.make_shareable(File.readlines(SEQUENCE_PATH, chomp: true).map(&:to_i))

      # The Context slot holding the calling Ractor's cursor.
      CURSOR_KEY = :emfsvg_bsd_rand_cursor
      private_constant :CURSOR_KEY

      class << self
        # The cursor is CONTEXT: +next+ advances it, so each Ractor replays
        # the sequence from where that Ractor got to.
        def next
          index = Claricle.context.fetch(CURSOR_KEY) { 0 }
          Claricle.context.store(CURSOR_KEY, index + 1)
          VALUES[index]
        end

        def reset
          Claricle.context.store(CURSOR_KEY, 0)
        end

        def values
          VALUES
        end
      end
    end
  end
end
