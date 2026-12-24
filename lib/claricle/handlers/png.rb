# frozen_string_literal: true

require_relative "../compat"
require "zlib"

require_relative "base"
require_relative "hub_convert"
require_relative "../models/inspection"
require_relative "../models/issue"
require_relative "../models/location"
require_relative "../models/report"

module Claricle
  module Handlers
    # A conformance issue's `code` has no upstream equivalent --
    # eikopixel-png's own hash carries no discriminant beyond the free-text
    # `message` -- so one is derived from the message's fixed wording with
    # every value-shaped detail stripped: parenthetical asides (`"(9, must
    # be one of 0, 2, 3, 4, 6)"`), and bare numbers such as the "1.0" in a
    # gAMA note. What is left is stable across which file produced the
    # issue; it changes only if a eikopixel-png release changes the wording
    # a message ships with.
    #
    # A sibling module, not nested inside `Png`, for the same reason
    # `EmfPlus` sits beside `Metafile` rather than inside it: the concern
    # is unrelated to PNG metadata interpretation, and keeping it apart
    # keeps both easier to read.
    module IssueCode
      PREFIX = "png."
      STRIP = [/\([^)]*\)/, /\d+(\.\d+)?/].freeze
      DEFAULT = "conform_finding"

      def self.for(message)
        slug = STRIP.reduce(message.to_s.downcase) { |text, pattern| text.gsub(pattern, " ") }
                    .gsub(/[^a-z]+/, "_")
                    .gsub(/\A_+|_+\z/, "")
        "#{PREFIX}#{slug.empty? ? DEFAULT : slug}"
      end
    end

    private_constant :IssueCode

    # Reads PNG metadata. It deliberately does not validate: eikopixel-png's
    # ValidationService would hand us a parsed ImageInfo for free, but it
    # runs conformance checks along the way, so `inspect` would mean
    # "conforms" for PNG and "metadata" for every other format (D17).
    class Png < Base
      include HubConvert

      formats :png

      # IHDR is a fixed 13-byte layout in the PNG spec: two 4-byte
      # dimensions then five single bytes. Hand-unpacking it agrees with
      # ImageInfo on a real file, which a spec pins.
      IHDR_LAYOUT = "NNC5"
      IHDR_BYTES = 13
      PHYS_LAYOUT = "NNC"
      PHYS_BYTES = 9
      # pHYs unit 1 is pixels per metre; unit 0 means aspect ratio only,
      # so there is no physical resolution to report.
      METRE_UNIT = 1
      METRES_PER_INCH = 0.0254

      # An allowlist, not "everything except IDAT". These two chunks are
      # the only ones `gather` ever reads the payload of -- everything
      # else is stepped over, so a PNG carrying a huge ancillary chunk
      # never costs more than its own 8-byte header where the IO can
      # seek. Where it cannot, `drain` reads those bytes and throws them
      # away, so what stays bounded there is memory, not bytes read
      # (D-bounded-read).
      WANTED_CHUNKS = %w[IHDR pHYs].freeze

      # eikopixel-png's own vocabulary, verified against ImageInfo#color_type
      # for all five types, so the two never disagree if a later slice does
      # reach for the validator. Note "palette", not "indexed" -- that is
      # the delegate's word for colour type 3.
      COLOR_SPACES = {
        0 => "grayscale",
        2 => "truecolor",
        3 => "palette",
        4 => "grayscale+alpha",
        6 => "truecolor+alpha"
      }.freeze

      # Lives out here rather than inside StructureScanner, its only
      # consumer, because the `header_at` guard added alongside it pushed
      # that class to 102 lines against Metrics/ClassLength's 100 --
      # measured by moving this back, which fires the cop. Headroom is two
      # lines, so item 03 should decompose the scanner rather than hoist
      # another constant.
      STRUCTURE_MESSAGES = {
        duplicate_ihdr: "duplicate IHDR chunk; a PNG datastream carries exactly one",
        missing_iend: "PNG datastream ends without an IEND chunk",
        duplicate_iend: "a second IEND chunk follows the end of the datastream",
        trailing_data: "unexpected bytes after the IEND chunk",
        # The whole record span against the bytes really left. Comparing
        # a payload length with remaining record bytes reads as
        # "declares 13 bytes but only 17 remain", which compares two
        # different units and tells the reader nothing.
        chunk_overruns: "chunk needs %d bytes but only %d remain in the file",
        header_residue: "%s left, too few for a chunk header",
        shorter_than_signature: "file is shorter than the PNG signature",
        ends_inside_record: "file ends inside the last chunk it declares"
      }.freeze

      # Headroom over IHDR_BYTES (13) and PHYS_BYTES (9): neither
      # `readable` nor `dpi` ever needs more of a wanted chunk than
      # that, so nothing here trusts a declared length past this cap --
      # not even for IHDR or pHYs themselves (D-bounded-read).
      MAX_CHUNK_READ = 32

      # How much `drain` discards per read when the IO cannot seek.
      # Deliberately its own number rather than MAX_CHUNK_READ: that cap
      # bounds what is KEPT in memory, this one only bounds how many
      # syscalls it takes to throw bytes away, and nothing it reads is
      # retained. Measured, draining a 20 MiB unwanted chunk off a real
      # pipe: 32 bytes took 655,360 reads and 5.29s, 16 KiB took 1,280
      # reads and 0.031s.
      DRAIN_BUFFER = 16_384

      # eikopixel-png's own iCCP/zTXt/iTXt validators each call
      # `Zlib::Inflate.inflate` on attacker-controlled bytes with no output
      # bound (measured against the installed 0.1.4 gem's
      # `validators/ancillary/{iccp,ztxt,itxt}_validator.rb`) --
      # `AncillaryBoundsGuard` below is what stands between that and this
      # handler's caller. 64 MiB is comfortably past every real ICC profile
      # measured against this guard (the largest of 24 profiles on this
      # machine is 55,280 bytes; a synthetic, structurally valid 40 MiB
      # profile was built and shown to pass) and a world away from the
      # unbounded case it replaces: a 1,043,730-byte PNG carrying one iCCP
      # chunk was measured driving `conformance_report` to a 2.19 GB peak
      # RSS before this guard existed.
      #
      # Cumulative across every watched chunk in the file, not a per-chunk
      # allowance -- eikopixel-png's own `zTXt`/`iTXt` validators retain each
      # decompressed chunk's text in a growing `context.store(:text_chunks,
      # ...)` array across the WHOLE file, not one at a time. A per-chunk-only
      # ceiling was measured letting eight 32 MiB zTXt chunks (each under it
      # individually) through a 261,196-byte PNG that drove a 654 MB peak RSS
      # -- the exact hazard this guard exists to stop, just split across
      # chunks instead of concentrated in one.
      MAX_DECOMPRESSED_BYTES = 64 * 1024 * 1024

      # What `ChunkReader#gather` collects. eikopixel-png's own chunk
      # object is gone from this handler entirely now that its bytes
      # come from a hand read rather than `StreamingReader#each_chunk`;
      # only `.type` and `.data` were ever read off it, so this replaces
      # it exactly.
      Chunk = Data.define(:type, :data)

      # Drives a chunk stream's raw IO directly, deciding purely from an
      # 8-byte header whether to read a chunk's payload or skip it --
      # kept apart from PNG metadata interpretation (IHDR/pHYs decoding,
      # dpi, colour spaces) so the two concerns stay easy to read apart.
      #
      # eikopixel-png 0.1.4 has no public API that exposes a chunk's
      # length+type without first reading its data (measured against
      # every method on `StreamingReader`), so bounding the read means
      # reading the header by hand and deciding before the payload is
      # ever touched.
      class ChunkReader
        def initialize(io)
          @io = io
        end

        # `into` doubles as the "already captured" record -- no separate
        # tracking is needed since `WANTED_CHUNKS` only has two entries
        # -- so a second chunk of a type already in `into` is skipped
        # exactly like an unwanted one, keeping only the first.
        def gather(into:)
          loop do
            length, type = read_header
            break unless type && type != "IEND"

            if wanted?(type, into)
              break unless capture!(type, length, into: into)
            else
              skip(length + 4) # payload plus the CRC, neither read here
            end
          end
        end

        private

        attr_reader :io

        # A wanted type not already in `into` -- the second of two
        # chunks sharing a type is treated exactly like an unwanted one.
        def wanted?(type, into)
          WANTED_CHUNKS.include?(type) && into.none? { |chunk| chunk.type == type }
        end

        # `nil` on a short payload or a short CRC -- either means this
        # chunk didn't fully arrive, so `gather` stops rather than
        # keeping a partial read.
        def capture!(type, length, into:)
          data = read_chunk_data(length)
          return nil unless data && read_crc

          into << Chunk.new(type: type, data: data)
          data
        end

        # `nil` on a short or absent header -- the same "stop, keep what
        # `into` already holds" outcome a truncated read used to reach
        # by raising and being rescued.
        def read_header
          header = io.read(8)
          return [nil, nil] unless header && header.bytesize == 8

          header.unpack("Na4")
        end

        # Reads at most MAX_CHUNK_READ bytes of a wanted chunk's
        # payload, and accounts for the rest of `length` by skipping it
        # -- so a chunk declaring more than the cap (an
        # attacker-labelled "IHDR", or simply a real IHDR with trailing
        # bytes) never leaves the stream misaligned for whatever chunk
        # comes next. `nil` on a short read: a wanted chunk that didn't
        # fully arrive is truncation, not something to keep.
        def read_chunk_data(length)
          wanted = [length, MAX_CHUNK_READ].min
          data = io.read(wanted)
          return nil unless data && data.bytesize == wanted

          skip(length - wanted) if length > wanted
          data
        end

        # Read, not skipped: a wanted chunk is only appended to `into`
        # once its CRC is confirmed present, matching eikopixel-png's own
        # atomic chunk read, which never hands `gather` a chunk whose
        # CRC didn't fully arrive either.
        def read_crc
          crc = io.read(4)
          crc && crc.bytesize == 4
        end

        # `seek`, unless the IO can't. A pipe and a `/dev/fd/<n>` onto
        # one both raise `Errno::ESPIPE` -- measured off a real pipe,
        # not assumed.
        #
        # Reaching that shape means naming the format:
        # `Image.new(format: :png, path: "/dev/fd/<n>")`. It is NOT
        # `Image.from_path`, which detects first, and detection reads
        # the stream -- a pipe hands its bytes out once, so inspection
        # reopens a path that has already moved past the signature.
        # Measured on the same pipe: `from_path` reports "failed" with
        # `png.ihdr_unreadable`, and the constructor with the format
        # given reports "ok". Widening that is the detector's business,
        # not this handler's.
        #
        # Falling back to reading and discarding in bounded increments
        # keeps memory capped even though the byte count read off a
        # pipe is not.
        def skip(length)
          io.seek(length, IO::SEEK_CUR)
        rescue Errno::ESPIPE
          drain(length)
        end

        def drain(length)
          remaining = length
          while remaining.positive?
            requested = [remaining, DRAIN_BUFFER].min
            chunk = io.read(requested)
            break unless chunk

            remaining -= chunk.bytesize
            break if chunk.bytesize < requested
          end
        end
      end

      # Walks the raw chunk stream for `iCCP`/`zTXt`/`iTXt` and asks one
      # question, kept running across every occurrence in the file: has
      # decompressing them exceeded `MAX_DECOMPRESSED_BYTES` IN TOTAL. Runs
      # BEFORE eikopixel-png ever sees the file, so a scan that exceeds it
      # never reaches the delegate's own unbounded `Zlib::Inflate.inflate`
      # at all.
      #
      # The total is cumulative across the whole file, not reset per chunk
      # -- see `MAX_DECOMPRESSED_BYTES`'s own comment for why a per-chunk
      # allowance alone is not enough.
      #
      # Deliberately does not stop at `IEND`, unlike `ChunkReader` above --
      # measured against the installed delegate, a chunk appended after
      # `IEND` is still inflated and reported, so stopping here would let a
      # bomb chunk placed after `IEND` bypass this guard while still
      # reaching eikopixel-png.
      #
      # Does not reuse `ChunkReader`'s CRC method or "nil on a short read"
      # discipline -- both exist there to decide whether to KEEP a chunk
      # for an inspection report, a different question. This class has its
      # own CRC check below (`#bomb_at?`), for a different reason: whether
      # to count a chunk's bytes toward the running total at all. A
      # truncated or structurally malformed chunk fails that question
      # harmlessly (see `#bomb?`) or is left for the real delegate to
      # report exactly as it does today.
      #
      # A real file (never a pipe): `conformance_report`'s own delegate
      # already requires one -- `FullLoadReader#read` rewinds its IO before
      # reading, which raises `Errno::ESPIPE` on a pipe today, before this
      # guard existed. `#skip` below relies on the same guarantee.
      class AncillaryBoundsGuard
        WATCHED = %w[iCCP zTXt iTXt].freeze
        private_constant :WATCHED

        def initialize(io)
          @io = io
          @total = 0
        end

        # `[chunk_type, byte_offset]` of the first watched chunk whose
        # decompression pushes the file's running total past the ceiling,
        # or `nil` if the whole file stays under it.
        def exceeded
          io.read(8) # the PNG signature -- alignment only, never validated here
          loop do
            header_offset = io.pos
            length, type = read_header
            break unless type

            hit = process(type, length, header_offset)
            return hit if hit
          end
          nil
        end

        private

        attr_reader :io

        def read_header
          header = io.read(8)
          return [nil, nil] unless header && header.bytesize == 8

          header.unpack("Na4")
        end

        # A watched type that exceeds the ceiling returns its own
        # `[type, header_offset]`; anything else (unwatched, watched but
        # safe, or watched but rejected on a check below) is skipped or
        # already consumed and returns `nil`.
        def process(type, length, header_offset)
          unless WATCHED.include?(type)
            skip(length)
            return nil
          end

          [type, header_offset] if bomb_at?(type, length)
        end

        # `false` on a short payload (truncation), a bad CRC, a chunk too
        # malformed to locate a compressed segment in, or one the real
        # validator would reject before ever decompressing it -- every one
        # of those answers "not a bomb" and leaves the chunk for the real
        # delegate to judge on its own terms.
        #
        # The CRC check matters for more than integrity: every installed
        # validator calls `check_crc` FIRST and stops on failure, so a
        # chunk with a bad CRC is never decompressed by the delegate at
        # all -- counting it here would inflate `@total` for bytes
        # eikopixel-png never actually produces.
        def bomb_at?(type, length)
          data = io.read(length)
          crc = io.read(4)
          return false unless data && data.bytesize == length && crc && crc.bytesize == 4
          return false unless crc.unpack1("N") == Zlib.crc32(type + data)

          compressed = compressed_segment(type, data)
          compressed ? bomb?(type, compressed) : false
        end

        # Mirrors the installed validators' own field layout AND their
        # compression-method check exactly
        # (`validators/ancillary/{iccp,ztxt,itxt}_validator.rb`), read
        # directly from that gem source rather than assumed -- a chunk
        # declaring anything other than method 0 (deflate) is rejected by
        # every validator before it ever decompresses, so counting it here
        # would be the same overcounting the CRC check above exists to
        # avoid. `getbyte`, not `[]` chained into `.ord`: a structurally
        # short chunk (no compression-flag byte after its keyword) must
        # answer "no compressed segment here", not raise.
        def compressed_segment(type, data)
          case type
          when "iCCP", "zTXt"
            null_pos = data.index("\0")
            return nil unless null_pos && data.getbyte(null_pos + 1)&.zero? # compression method

            data[(null_pos + 2)..]
          when "iTXt"
            itxt_compressed_segment(data)
          end
        end

        def itxt_compressed_segment(data)
          first = data.index("\0")
          return nil unless first && data.getbyte(first + 1) == 1 && data.getbyte(first + 2)&.zero? # flag, method

          second = data.index("\0", first + 3)
          return nil unless second

          third = data.index("\0", second + 1)
          third && data[(third + 1)..]
        end

        # Ruby stdlib's block form of `Zlib::Inflate#inflate` yields
        # decompressed output incrementally rather than materializing all
        # of it before returning -- a `return` inside the block (see
        # `#accumulate` below) aborts the decompression already in
        # progress, the same non-local-exit mechanism any `each`-style
        # iterator supports. Measured against the real
        # bomb's own iCCP payload: peak memory stayed proportional to the
        # abort threshold (~39 MiB aborting at 10 MiB, ~101 MiB aborting at
        # `MAX_DECOMPRESSED_BYTES`), not the 2.19 GB an unbounded call
        # produces.
        #
        # Checked against `@total` (this chunk's own running count on top
        # of every prior chunk's) so a single huge chunk still aborts
        # mid-stream exactly as before, AND several sub-ceiling chunks are
        # caught once their sum crosses it. `@total` is only committed once
        # this chunk decompresses cleanly AND (for iTXt) its text is valid
        # UTF-8 -- a chunk that fails either never reaches eikopixel-png's
        # own `store_profile_info`/`store_text_info` either (every
        # validator calls `check_decompression` first and stops on
        # failure; iTXt's own `check_decompression` additionally rejects
        # invalid UTF-8 before ever storing), so it must not inflate the
        # running total.
        #
        # `Zlib::Error` (malformed zlib data) answers "not a bomb" -- the
        # real delegate already reports its own "decompression failed" for
        # that shape, and this must not take over reporting a different
        # problem for input that was never actually a bomb.
        def bomb?(type, compressed)
          this_chunk, text = decompressed_size(compressed, keep_text: type == "iTXt")
          return true if this_chunk.nil?
          # No `.dup`: `text` is this method's own local, built fresh by
          # `#accumulate` and never read again after this line, so
          # mutating its encoding in place is safe and avoids copying up
          # to `MAX_DECOMPRESSED_BYTES` just to check it.
          return false if type == "iTXt" && !text.force_encoding(Encoding::UTF_8).valid_encoding?

          @total += this_chunk
          false
        rescue Zlib::Error
          false
        end

        # This chunk's own full decompressed byte count and (only when
        # `keep_text` -- iTXt only, where UTF-8 validity has to be checked
        # against the actual decompressed text) the text itself, or `nil`
        # the moment `@total` plus what has decompressed so far crosses the
        # ceiling -- checked incrementally, so a single huge chunk still
        # aborts mid-stream rather than after materializing all of it.
        # Retaining the bytes for iTXt costs no more than the real
        # delegate already pays: `store_text_info` also holds the whole
        # decompressed text at once, and this is bounded by the same
        # ceiling either way.
        #
        # `zstream.finished?`, not just an absence of `Zlib::Error`: the
        # incremental block form completes without raising for a stream
        # missing only its trailing checksum (measured -- a 40 MiB payload
        # with its last checksum byte cut off yields the full 40 MiB here
        # and `finished? == false`), where `Zlib::Inflate.inflate` (the
        # module method the real validators call) raises `Zlib::BufError`
        # on the identical bytes. Without this check that chunk's bytes
        # would wrongly join `@total` for a chunk the delegate itself would
        # reject and never retain -- raising here routes it through the
        # same `rescue Zlib::Error` below every other malformed chunk
        # already takes, rather than inventing a second "not a bomb" path.
        def decompressed_size(compressed, keep_text:)
          zstream = Zlib::Inflate.new
          this_chunk, text = accumulate(zstream, compressed, keep_text)
          return [nil, nil] if this_chunk.nil?
          raise Zlib::BufError, "truncated zlib stream" unless zstream.finished?

          [this_chunk, text]
        ensure
          zstream&.close unless zstream&.closed?
        end

        # `[nil, nil]` the moment `@total` plus what has decompressed so
        # far crosses the ceiling -- checked incrementally, so a single
        # huge chunk still aborts mid-stream rather than after
        # materializing all of it.
        def accumulate(zstream, compressed, keep_text)
          this_chunk = 0
          text = keep_text ? +"" : nil
          zstream.inflate(compressed) do |piece|
            this_chunk += piece.bytesize
            return [nil, nil] if @total + this_chunk > MAX_DECOMPRESSED_BYTES

            text << piece if text
          end
          [this_chunk, text]
        end

        def skip(length)
          io.seek(length + 4, IO::SEEK_CUR) # payload plus the CRC, neither read here
        end
      end

      # Builds the `Report` a conform operation returns, kept apart from
      # PNG metadata interpretation for the same reason `ChunkReader`
      # above is -- and, like it, a nested class rather than a sibling:
      # `report` is PNG conformance specifically, where `IssueCode` above
      # is free-text-message slugging that owes nothing to PNG at all.
      class ConformanceMapper
        # eikopixel-png's own `Models::ValidationError`, read attribute by
        # attribute -- measured against the installed 0.1.8 gem, not
        # assumed. Up to 0.1.4 the context handed back a Hash keyed
        # `chunk_type, message, severity, offset`; 0.1.8 builds a model
        # instead, where the offset is `chunk_offset` and the old
        # `values_at` reach into a Hash is gone. `chunk_type` is a String
        # on every reachable row (a real 4-byte chunk name, or the
        # pseudo-name "SIGNATURE" for the whole-file signature check);
        # `chunk_offset` is nil wherever the check runs before a chunk is
        # even located, e.g. a missing IEND.

        # A chunk declaring a length near the 32-bit ceiling sends the
        # delegate's own `io.read(length)` past what a single read
        # syscall accepts, and on a platform that rejects the length
        # outright that fails at the OS boundary before any
        # `ValidationContext` result exists at all -- measured,
        # `Errno::EINVAL` from `io_fread`, on declared lengths at and
        # above 0x80000000.
        #
        # WHICH platform is load-bearing, and it is why this list can
        # look dead on a green CI run. macOS `read(2)` refuses a length
        # above INT_MAX; Linux caps the transfer at 0x7ffff000 and
        # returns short instead, so the delegate never raises there and
        # reports ordinary nonconformance. Measured both ways on the same
        # 16-byte input: `arm64-darwin25` raised `Errno::EINVAL`,
        # `x86_64-linux` (ruby:3.3.12, CI's platform) returned 16 bytes.
        # The spec pins the mapping below by raising the errno directly
        # rather than by finding an input that produces it here.
        #
        # This is the PNG analogue of the EMF row in 03-conform.md: the
        # delegate's *reporting style* is an
        # exception, but the meaning is the same nonconformance a
        # returned issue would carry, so it goes on the allowlist rather
        # than the generic exit 4.
        MALFORMED_INPUT = [Errno::EINVAL].freeze
        MALFORMED_CODE = "#{IssueCode::PREFIX}chunk_length_unreadable".freeze
        MALFORMED_MESSAGE = "a chunk declared a length the file could not supply"
        TRUNCATED_CODE = "#{IssueCode::PREFIX}delegate_truncated".freeze
        TRUNCATED_MESSAGE = "PNG input ended before validation could complete"

        # Claricle's own finding, not a mapped eikopixel-png message -- same
        # treatment MALFORMED_CODE above gets, and for the same reason:
        # there is no upstream type to synthesize one from.
        BOUND_EXCEEDED_CODE = "#{IssueCode::PREFIX}decompression_bound_exceeded".freeze

        # Never `validate_file` (03-conform.md): it hands back a
        # `FileAnalysis` with chunk and offset already discarded, and
        # both it and `result.validation_result.errors` report
        # `chunk_type: nil, chunk_offset: nil` for the same input.
        # Location survives only on the `ValidationContext` this builds
        # by hand.
        #
        # All three buckets, not `all_errors` alone: a conformant file
        # still carries `all_info` (a gAMA note, measured on a real
        # PngSuite fixture), and reading errors only would silently drop
        # it -- which breaks D8's tri-state, since info must never
        # disappear from a clean file's report.
        #
        # `image.with_path`, not `image.with_source`: the delegate's own
        # `FullLoadReader` takes a path or an IO and opens its own handle
        # either way (03-conform.md's Design table names the path
        # constructor), so nothing here needs to hand over an already-open
        # file. `AncillaryBoundsGuard` runs first, inside that same block --
        # one Tempfile for a content-born image, not two -- and
        # short-circuits before `eikopixel-png` ever opens the file if any
        # watched chunk would decompress past its ceiling (see the class
        # above for why).
        def self.report(image)
          image.with_path do |path|
            hit = File.open(path, "rb") { |io| AncillaryBoundsGuard.new(io).exceeded }

            hit ? report_for(image, [bound_exceeded_issue(*hit)]) : report_for(image, mapped_issues(path))
          end
        rescue *MALFORMED_INPUT
          report_for(image, [malformed_issue])
        rescue IOError => e
          raise unless e.is_a?(EOFError) || e.message == "data truncated"

          report_for(image, [truncated_issue])
        end

        def self.report_for(image, issues)
          Models::Report.new(source_path: image.path, format: image.format.to_s, issues: issues)
        end

        def self.mapped_issues(path)
          context = validated_context(path)

          (context.all_errors + context.all_warnings + context.all_info).map { |raw| issue_from(raw) }
        end

        def self.validated_context(path)
          reader = ::Eikopixel::Png::Readers::FullLoadReader.new(path)
          service = ::Eikopixel::Png::Services::ValidationService.new(reader, path)
          service.validate
          service.context
        ensure
          reader&.close
        end

        def self.issue_from(raw)
          message = utf8(raw.message)

          Models::Issue.new(
            severity: raw.severity.to_s, code: IssueCode.for(message), message: message,
            location: location_for(chunk_name(raw.chunk_type), raw.chunk_offset)
          )
        end

        def self.utf8(value)
          value.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        end

        # The delegate uses pseudo-names such as SIGNATURE as well as real
        # four-letter chunk types, so preserve every name that can be
        # represented safely instead of applying the structural scanner's
        # narrower chunk-type grammar. Binary names still retain their byte
        # offset while the unsafe label is omitted.
        def self.chunk_name(value)
          return if value.nil? || !value.valid_encoding?

          value.encode(Encoding::UTF_8)
        rescue EncodingError
          nil
        end

        # nil rather than an all-nil Location: chunk_type is populated on
        # every row reachable through this delegate (measured), but
        # nothing here should invent a location for a hash shape a later
        # eikopixel-png release might still hand back with neither field
        # set.
        def self.location_for(chunk_type, offset)
          return nil if chunk_type.nil? && offset.nil?

          Models::Location.new(chunk: chunk_type, byte_offset: offset)
        end

        def self.malformed_issue
          Models::Issue.new(severity: "error", code: MALFORMED_CODE, message: MALFORMED_MESSAGE)
        end

        # eikopixel-png raises EOFError for empty input and `IOError: data
        # truncated` for the other sub-signature lengths. Treat only those
        # parser outcomes as nonconformance while propagating unrelated IO
        # failures.
        def self.truncated_issue
          Models::Issue.new(severity: "error", code: TRUNCATED_CODE, message: TRUNCATED_MESSAGE)
        end

        # `offset` is real, not invented: `AncillaryBoundsGuard` read it off
        # the chunk's own 8-byte header while scanning.
        def self.bound_exceeded_issue(chunk_type, offset)
          Models::Issue.new(
            severity: "error", code: BOUND_EXCEEDED_CODE,
            message: "the #{chunk_type} chunk's compressed payload decompresses past the safety bound",
            location: Models::Location.new(chunk: chunk_type, byte_offset: offset)
          )
        end

        private_class_method :report_for, :mapped_issues, :validated_context,
                             :issue_from, :location_for, :malformed_issue, :bound_exceeded_issue
      end

      private_constant :ConformanceMapper

      # Chunk-sequence faults eikopixel-png 0.1.4 does not correctly
      # report (D23). Reads ONLY 8-byte chunk headers and seeks over
      # every payload, so the bytes read are 8 x the HEADERS EXAMINED --
      # measured 24 bytes for a 75-byte file and for a 10 MiB one. Not
      # "independent of file size", which overstates it: a 20-byte
      # IEND-only stream reads 8 bytes, and 100 empty chunks plus IEND read
      # 808 (the 100 alone read 800). The
      # guarantee is that no payload is ever read, whatever it declares.
      #
      # Beside `ChunkReader` rather than inside it: that one stops at
      # IEND, keeps payloads, and supports a non-seekable pipe through
      # `drain`. This needs `io.size` and absolute seeks, treats a short
      # read as a fault rather than an ending, and classifies what lies
      # past IEND.
      class StructureScanner
        SIGNATURE_BYTES = 8
        HEADER_BYTES = 8
        # Length field, type and CRC: what a chunk costs beyond its payload.
        FRAMING_BYTES = 12
        # REC-PNG-20031110 5.4 restricts a type code to four ASCII
        # letters. Anything else is not a name, and handing raw bytes to
        # `Location#chunk` is not merely untidy -- a high byte makes
        # lutaml raise, which would take the scan down on exactly the
        # malformed input this exists to report.
        LETTERS = /\A[A-Za-z]{4}\z/

        # Where the walk stopped, carrying the header it stopped on so
        # the terminal issue never re-reads one.
        Stop = Data.define(:state, :offset, :length, :type)

        def initialize(io)
          @io = io
          @size = io.size
          @seen_ihdr = false
        end

        # Byte-ordered, with the terminal issue last. Empty for a
        # well-formed datastream -- never nil.
        #
        # Memoized because scanning twice would append twice, and the
        # bounded-read guarantee would go with it. Both exits return the
        # same accumulator, so they cannot drift apart into two contracts.
        def issues
          @issues ||= scan
        end

        private

        def scan
          found = []
          return found << rangeless("png.chunk_truncated", :shorter_than_signature) if @size < SIGNATURE_BYTES

          @found = found
          terminate(walk)
          found
        end

        # Ends in exactly one of three states, and the short-file guard
        # above is what keeps that true: with `size` at least 8 and
        # `offset` only advancing when a whole record fits,
        # `size - offset` can never go negative.
        def walk
          offset = SIGNATURE_BYTES
          until offset == @size
            length, type = header_at(offset)
            return Stop[:truncated, offset, length, type] unless record_fits?(offset, length)

            note_duplicate(type, offset, span(length))
            offset += span(length)
            return Stop[:complete, offset, nil, nil] if type == "IEND"
          end
          Stop[:ended, offset, nil, nil]
        end

        def terminate(stop)
          return @found << truncated(stop) if stop.state == :truncated
          return @found << rangeless("png.chunk_truncated", :ends_inside_record) unless reached?(stop.offset)

          case stop.state
          when :ended then @found << rangeless("png.missing_iend", :missing_iend, chunk: "IEND")
          when :complete then trailing(stop.offset)
          end
        end

        # `record_fits?` proves a record fits inside `io.size`. It never
        # proves those bytes EXIST: this walk reads headers and nothing
        # else, so a stream ending INSIDE its last record walks to a clean
        # verdict. Measured before this guard -- a 45-byte PNG cut to 41,
        # losing only IEND's CRC, reported no issues at all: the header at
        # offset 33 read fine and bytes 41 to 44 were never asked for.
        #
        # Keyed off what the WALK consumed, never off `@size`. A guard on
        # `@size` would call an over-reporting whole file truncated, which
        # is the same defect pointing the other way.
        #
        # One byte settles it, and it costs one seek on a clean file.
        def reached?(offset)
          return true if offset.zero?

          @io.seek(offset - 1)
          @io.read(1)&.bytesize == 1
        end

        # Only a COMPLETE repeat counts. The bounds test above returns
        # first, so a repeated IHDR whose record is cut never arrives
        # here -- which is the right answer, since its range would name
        # bytes the file does not contain.
        def note_duplicate(type, offset, span)
          return unless type == "IHDR"

          @found << issue("png.duplicate_ihdr", STRUCTURE_MESSAGES[:duplicate_ihdr], offset, span, "IHDR") if @seen_ihdr
          @seen_ihdr = true
        end

        # The range is what is really there, not what was declared: a
        # half-open range must never name bytes the file lacks.
        #
        # Stated against a TRUTHFUL `io.size`, which this scanner documents
        # rather than enforces. Under a size that over-reports, this range and
        # `trailing`'s both name bytes past EOF -- measured, a real file
        # truncated to 41 bytes after `io.size` was captured yields
        # byte_offset 56, which is 15 bytes past its end. That is the deferred
        # gap the over-reporting examples in the spec pin as known.
        def truncated(stop)
          remaining = @size - stop.offset
          message =
            if stop.length
              format(STRUCTURE_MESSAGES[:chunk_overruns], span(stop.length), remaining)
            else
              format(STRUCTURE_MESSAGES[:header_residue], bytes_phrase(remaining))
            end
          issue("png.chunk_truncated", message, stop.offset, remaining, letters(stop.type))
        end

        # Everything past IEND is outside the datastream and gets exactly
        # one issue over the whole remainder.
        def trailing(offset)
          remaining = @size - offset
          return if remaining.zero?

          @found <<
            if complete_iend_at?(offset)
              issue("png.duplicate_iend", STRUCTURE_MESSAGES[:duplicate_iend], offset, remaining, "IEND")
            else
              issue("png.trailing_data", STRUCTURE_MESSAGES[:trailing_data], offset, remaining, nil)
            end
        end

        # A type code alone is not a chunk. Calling a nine-byte remainder
        # whose header declares 25 "a second IEND chunk" asserts a record
        # that is not there -- the same completeness rule `note_duplicate`
        # obeys.
        def complete_iend_at?(offset)
          length, type = header_at(offset)
          type == "IEND" && record_fits?(offset, length)
        end

        # The whole record, payload and framing together.
        def span(length) = FRAMING_BYTES + length

        # Under a truthful `io.size` a residue is 1 to 7 bytes, so the
        # singular is reachable -- the over-reporting rows in the spec do
        # reach larger values, e.g. "1000 bytes left". Either way
        # "1 bytes left" is copy a person reads while something is wrong.
        def bytes_phrase(count) = "#{count} byte#{"s" unless count == 1}"

        # The one completeness rule, in one place. `walk` and
        # `complete_iend_at?` are its callers -- writing it twice, once as an
        # overrun test and once as its inverse, is how the two drift apart.
        # (`note_duplicate` does NOT call it; it is handed the span `walk`
        # already computed.)
        def record_fits?(offset, length)
          !length.nil? && offset + span(length) <= @size
        end

        # nil when no header fits, which `walk` reads as truncation.
        #
        # The size test is not enough on its own, because it trusts
        # `io.size`. A short or absent read is checked too, so the walk
        # stays total even where that number lies -- measured, `read(8)`
        # at EOF returns nil and `nil.unpack` raises NoMethodError. A
        # short read is a fault here exactly as it is everywhere else in
        # this scanner, not an ending. `ChunkReader#read_header` already
        # takes the same care for the same reason -- cited by NAME, not by
        # line: a same-file line range rots the moment anything above it
        # moves, which is exactly how this comment was wrong once already.
        def header_at(offset)
          return nil if offset + HEADER_BYTES > @size

          @io.seek(offset)
          header = @io.read(HEADER_BYTES)
          return nil unless header&.bytesize == HEADER_BYTES

          header.unpack("Na4")
        end

        def letters(type)
          type if type&.match?(LETTERS)
        end

        def issue(code, message, offset, length, chunk)
          Models::Issue.new(
            severity: "error", code: code, message: message,
            location: Models::Location.new(byte_offset: offset, byte_length: length, chunk: chunk)
          )
        end

        # Absent is not zero: a fault with no chunk to point at carries no
        # range rather than an invented one at EOF.
        def rangeless(code, key, chunk: nil)
          Models::Issue.new(severity: "error", code: code, message: STRUCTURE_MESSAGES[key],
                            location: Models::Location.new(chunk: chunk))
        end
      end

      # Turns a parsed IHDR (plus the rest of the chunk list, for dpi) into
      # an Inspection model. Its own concern -- IHDR metadata, not
      # conformance -- so it is its own nested class rather than more
      # top-level methods on Png, matching the pattern already used for
      # ChunkReader, AncillaryBoundsGuard, ConformanceMapper and
      # StructureScanner above.
      class MetadataInspector
        # A signature-only file yields zero chunks and raises nothing, and a
        # well-formed chunk can carry a short payload -- unpack returns nils
        # for the missing fields rather than failing. Both are measured, so
        # absence of an exception proves nothing and this gate is what makes
        # "the metadata parsed" a real claim (D17).
        def self.usable_ihdr?(ihdr)
          !ihdr.nil? && ihdr.data.bytesize == IHDR_BYTES
        end

        def self.readable(image, ihdr, chunks)
          width, height, depth, color_type, *encoding = ihdr.data.unpack(IHDR_LAYOUT)

          Models::Inspection.new(
            format: image.format.to_s,
            width: width.to_f, height: height.to_f,
            dpi: dpi(chunks), color_space: COLOR_SPACES[color_type],
            meta: meta(depth, encoding), parse_status: "ok"
          )
        end

        # Inspection has named slots for dimensions, dpi and colour space;
        # what is left of IHDR is format-native, so it goes here.
        def self.meta(depth, encoding)
          compression, filter, interlace = encoding

          { "bit_depth" => depth, "compression" => compression,
            "filter" => filter, "interlace" => interlace }
        end

        def self.unreadable(image)
          Models::Inspection.new(
            format: image.format.to_s,
            parse_status: "failed",
            issues: [unreadable_issue]
          )
        end

        # One message for every way the header can be unreadable: absent,
        # the wrong length, or never reached because the read itself failed.
        # Naming only the length case would misdescribe the other two.
        def self.unreadable_issue
          Models::Issue.new(
            severity: "error",
            code: "png.ihdr_unreadable",
            message: "PNG header (IHDR) could not be read"
          )
        end

        # nil when pHYs is absent, and nil when it records an aspect ratio
        # rather than a physical unit. Both are ordinary files, not errors.
        #
        # The length is checked before unpacking, because unpack skips a
        # directive it has too few bytes for but keeps reading the rest
        # from where it started. Measured across every length below 9:
        # 1 to 3 give [nil, nil, 1], which passes the unit check and then
        # multiplies nil. 5 to 7 give [value, nil, 1], which the axis check
        # below rejects on its own. So this gate stops a crash, not a wrong
        # number.
        def self.dpi(chunks)
          phys = chunks.find { |chunk| chunk.type == "pHYs" }
          return nil unless phys && phys.data.bytesize >= PHYS_BYTES

          # dpi is a single number, so a PNG with non-square pixels has no
          # one value to report -- and reporting the x axis alone would say
          # 72 for an image that is 72x144. Measured: X=2835 Y=5669 is
          # exactly that case. Unequal axes give nil rather than half the
          # truth.
          horizontal, vertical, unit = phys.data.unpack(PHYS_LAYOUT)
          return nil unless unit == METRE_UNIT && horizontal == vertical

          horizontal * METRES_PER_INCH
        end
      end

      private_constant :IHDR_LAYOUT, :IHDR_BYTES, :PHYS_LAYOUT, :PHYS_BYTES,
                       :METRE_UNIT, :METRES_PER_INCH, :WANTED_CHUNKS,
                       :COLOR_SPACES, :STRUCTURE_MESSAGES, :MAX_CHUNK_READ, :DRAIN_BUFFER,
                       :MAX_DECOMPRESSED_BYTES, :Chunk, :ChunkReader, :StructureScanner,
                       :AncillaryBoundsGuard, :MetadataInspector

      def inspection(image)
        chunks = read_chunks(image)
        ihdr = chunks.find { |chunk| chunk.type == "IHDR" }

        return MetadataInspector.unreadable(image) unless MetadataInspector.usable_ihdr?(ihdr)

        MetadataInspector.readable(image, ihdr, chunks)
      end

      # eikopixel-png's own mapping is documented on `ConformanceMapper.report`
      # above. Structural issues run FIRST (D23): a cheap bounded-header
      # pass answering whether the chunk sequence is well-formed, before
      # the delegate's semantic opinions. Neither short-circuits nor
      # dedupes against the other -- they were never designed to agree,
      # and each catches shapes the other misses (a duplicate IHDR here,
      # a bad signature only there), so both ship as-is.
      def conformance_report(image)
        Compat.require_delegate("eikopixel-png")

        Models::Report.new(source_path: image.path, format: image.format.to_s,
                           issues: structural_issues(image) + ConformanceMapper.report(image).issues)
      end

      private

      # Lazily required (D5): the detector's `emf` is the sole eager
      # delegate, and a gem should not pay for a parser it may never use.
      #
      # `StreamingReader.open`, not `FullLoadReader.new`. The full reader
      # is `read_until: :eof`, and using it cost three separate defects,
      # all measured:
      #
      # - it reads PAST `IEND`. A valid `pHYs` chunk appended after a
      #   complete PNG was reported as that file's DPI (72.009), and two
      #   concatenated PNGs reported `"failed"` although the first image
      #   is perfectly readable.
      # - it owns the file it opens and closes it only on `#close`, which
      #   this never called. 100 inspections held 100 descriptors open
      #   until GC.
      # - it accepts only a String, so `Image.from_path(Pathname(...))`
      #   detected and read fine and then raised `NoMethodError` on
      #   `rewind` -- an exit-4 defect code for ordinary library input.
      #
      # The streaming reader stops at `IEND` itself, closes its own file,
      # and takes a Pathname.
      #
      # `chunks` is built outside the block and returned by both exits, so
      # a failure part-way through keeps what was already read. Dropping
      # it cost a real defect: a complete IHDR followed by two stray bytes
      # raised the truncation error and reported "PNG header (IHDR) could
      # not be read" for a header this had just read.
      #
      # A truncated chunk no longer raises to get that behaviour --
      # `ChunkReader#gather` reads its own header, payload and CRC by
      # hand and stops the loop on any short read, so "keep what's
      # already collected" is just where the loop ends, not something
      # caught here.
      def read_chunks(image)
        Compat.require_delegate("eikopixel-png")

        chunks = []
        image.with_path do |path|
          Eikopixel::Png::Readers::StreamingReader.open(path) { |reader| ChunkReader.new(reader.io).gather(into: chunks) }
        end
        chunks
      # `gather` no longer hands a declared length to `#read` unbounded,
      # so `Errno::EINVAL` (what a chunk declaring 0x8000000d bytes used
      # to produce asking the OS for that many, on a platform whose
      # `read(2)` refuses a length above INT_MAX -- macOS does, Linux
      # does not) and the reader's own
      # `IOError: data truncated` cannot happen from THIS path any more
      # -- measured against eikopixel-png 0.1.4 rather than assumed. This
      # is scoped to malformed input, not "impossible in general": an
      # `IOError` from an IO that closes unexpectedly mid-inspection
      # would still be a real defect and still propagate to exit 4.
      #
      # ENOENT is deliberately absent. A file that vanished is not
      # malformed input, and absorbing it reported "PNG header (IHDR)
      # could not be read" about a file that was no longer there. It
      # propagates, and the runner already maps it to exit 2 -- the code
      # the README gives for a missing file.
      #
      # Eikopixel::Png::Error stays named although no code path in 0.1.4
      # raises it: it is the delegate's declared parse failure, the
      # gemspec admits every later 0.1.x, and a patch release that starts
      # raising it would otherwise turn a bad file into exit 4. ParseError
      # descends from it, so naming both is redundant.
      rescue Eikopixel::Png::Error
        chunks
      end

      # The structural pre-pass (D23), called from `conformance_report`.
      # Opens and closes the scanner's file independently of the
      # delegate.
      #
      # Refuses a non-regular path rather than handing it to
      # `StructureScanner`, which needs a truthful `io.size` and absolute
      # seeks -- neither exists for a pipe. Measured, each wrong a
      # different way: a named FIFO gives `io.size` 0 (fstat reports no
      # size for one), so a well-formed PNG came back
      # `shorter_than_signature`; a `/dev/fd/<n>` pipe gives `io.size` the
      # buffered byte count, so the walk proceeds and its first `io.seek`
      # raises `Errno::ESPIPE` uncaught. `InvocationError` names this a
      # caller problem, same as `claricle.rb`'s own path/pattern check --
      # unlike `ChunkReader` below, which only skips forward and drains
      # past `Errno::ESPIPE`, this scanner cannot read a whole unseekable
      # stream just to learn its size without losing the bounded-read
      # guarantee the class documents.
      #
      # Checked on `image.path` directly, before `with_path` ever opens
      # anything: nil for a content-born image, which always gets a
      # Tempfile from `with_path` and so never needs the check, and for a
      # path-born image the same string `with_path` would yield. Checking
      # first also means never re-opening a FIFO an earlier read in this
      # call (detection, `read_chunks`) already drained -- that has no
      # writer left, so a second open would hang rather than raise.
      #
      # `File.stat`, not `File.file?`: `file?` alone is also false for a
      # path that never existed, and raising InvocationError for THAT would
      # swallow `Errno::ENOENT` -- the exact fault `read_chunks` below
      # deliberately leaves unrescued so it propagates. `File.stat` raises
      # that same ENOENT itself for a missing path, before `ftype` is ever
      # reached, so a vanished path still gets the genuine error rather than
      # a misleading "not a regular file". `ftype`, not `file?`, because
      # `file?` was already the right call for THIS check (it follows a
      # symlink to its target, `ftype` on the path alone does not -- a
      # symlink to a regular file must still pass); `File.stat(p).ftype`
      # gets both properties from the one syscall `file?` and `exist?`
      # needed two of.
      def structural_issues(image)
        image.path&.then { |p| raise InvocationError, "not a regular file: #{p}" unless File.stat(p).ftype == "file" }

        image.with_path { |path| File.open(path, "rb") { |io| StructureScanner.new(io).issues } }
      end
    end
  end
end
