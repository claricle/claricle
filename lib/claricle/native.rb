# frozen_string_literal: true

require "fiddle"
require "fiddle/struct"
require "json"
require "rbconfig"

require_relative "context"

module Claricle
  # Loads the claricle-ffi cdylib's hub family (`claricle_v1_*`) and calls its
  # entry points (claricle/claricle#146).
  #
  # The shared library is looked up in this order:
  #   1. ENV["CLARICLE_NATIVE_LIB"] — exact file path; when set, nothing else
  #      is searched.
  #   2. `lib/eikogram/svg/native/<filename>` inside the installed `eikogram-svg`
  #      gem, which ships the precompiled claricle-ffi cdylib in its platform
  #      gems (and in a local path bundle, inside the checked-out repository).
  #
  # A missing library — or one built before the hub family existed (it lacks
  # `claricle_v1_convert`) — is NOT an error: {Claricle::Native} reports
  # unavailable and the gem keeps its existing Ruby conversion handlers. A
  # library that exists but fails to load raises {NativeError}.
  #
  # Ractor contract: the hub opens in the MAIN Ractor only. Fiddle is
  # Ractor-unsafe (`Fiddle::Handle.new` raises Ractor::UnsafeError outside
  # the main Ractor), so a worker Ractor never probes: {Native.library}
  # answers nil there, `Claricle::Registry.formats` lists no hub-only
  # format and a hub-only conversion raises {UnsupportedFormat} exactly as
  # on a machine without the library — the Ruby handlers keep carrying
  # every pair they cover.
  #
  # Binding decision (vectory-rs/crates/claricle-ffi/README.md): Fiddle +
  # cdylib with caller-allocated output buffers — zero runtime gem
  # dependencies, the svgpng-precedent convention.
  module Native
    LIBRARY_ENV = "CLARICLE_NATIVE_LIB"
    LIBRARY_KEY = :claricle_native_library
    private_constant :LIBRARY_KEY

    # Wire codes, in the order claricle_v1_formats lists them. The library
    # answers the same list, so the code table is derived from the loaded
    # library at runtime; this constant documents the contract and is pinned
    # against the library by a spec. `wmf` is a source-only format added in
    # claricle 0.4.5, and the eight raster codec formats (`jpeg` through
    # `heic`) arrived in claricle 0.4.12 / claricle-ffi 0.1.1. A library
    # built before those lists a prefix of this table.
    FORMAT_CODES = {
      svg: 0, emf: 1, cgm: 2, pdf: 3, ps: 4, png: 5, dib: 6, qr: 7, wmf: 8,
      jpeg: 9, webp: 10, tiff: 11, gif: 12, bmp: 13, avif: 14, jxl: 15, heic: 16
    }.freeze

    # Hub statuses (claricle-ffi's hub.rs).
    STATUS_OK = 0
    STATUS_INVALID_ARGUMENT = 1
    STATUS_UNSUPPORTED = 2
    STATUS_DECODE = 3
    STATUS_PROJECTION = 4
    STATUS_SERIALIZE = 5

    # The library exists but its ABI failed to load, or a call failed at the
    # ABI boundary (bad status, bad JSON body).
    class NativeError < ::Claricle::Error; end

    # One hub conversion call that answered a nonzero status. `status` is the
    # ABI status and `payload` the parsed JSON error body (nil when the body
    # was not JSON).
    class CallError < ::Claricle::Error
      attr_reader :status, :payload

      def initialize(status, payload, message)
        @status = status
        @payload = payload
        super(message)
      end
    end

    # The caller-allocated ClaricleBuf plumbing for one ABI call: allocate,
    # copy out, and always free native and Ruby allocations on every exit.
    module Buffers
      # Mirrors `struct ClaricleBuf` in vectory-rs/crates/claricle-ffi
      # (caller-allocated: pointer + length).
      BUF = Fiddle::CStructBuilder.create(Fiddle::CStruct,
                                          [Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T],
                                          %w[ptr len]).freeze
      private_constant :BUF

      module_function

      # Calls the two-output hub convert entry point. Answers
      # `[status, bytes, meta]` after copying both outputs out and freeing
      # every buffer.
      def convert(function, free, content, from_code, to_code)
        input = own_bytes(content)
        out_bytes = new_buf
        out_meta = new_buf
        status = function.call(input, content.bytesize, from_code, to_code,
                               out_bytes.to_ptr, out_meta.to_ptr)
        [status, read(out_bytes), read(out_meta)]
      ensure
        release(out_bytes, free)
        release(out_meta, free)
        input&.call_free
      end

      # Calls a one-output JSON listing entry point. Answers
      # `[status, body]` after copying the body out and freeing the buffer.
      def listing(function, free)
        out = new_buf
        status = function.call(out.to_ptr)
        [status, read(out)]
      ensure
        release(out, free)
      end

      def new_buf
        buf = BUF.malloc(Fiddle::RUBY_FREE)
        buf.to_ptr[0, BUF.size] = "\0".b * BUF.size
        buf
      end

      def read(buf)
        buf.ptr.null? ? "".b : buf.ptr[0, buf.len].b
      end

      def release(buf, free)
        return unless buf

        free.call(buf.to_ptr)
        buf.to_ptr.call_free
      end

      def own_bytes(content)
        bytes = content.to_s.b
        pointer = Fiddle::Pointer.malloc([bytes.bytesize, 1].max, Fiddle::RUBY_FREE)
        pointer[0, bytes.bytesize] = bytes
        pointer
      end
    end

    # Opens one cdylib and owns the hub family's entry points.
    class Library
      REQUIRED_SYMBOLS = %w[
        claricle_v1_abi_version claricle_v1_convert claricle_v1_free
        claricle_v1_formats claricle_v1_matrix
      ].freeze
      private_constant :REQUIRED_SYMBOLS

      attr_reader :path

      # Opens the library at `path`, or nil when it does not carry the hub
      # family's symbols (an eikogram-svg release built before the hub lane).
      def self.open(path)
        handle = Fiddle::Handle.new(path, Fiddle::RTLD_NOW)
        return nil unless REQUIRED_SYMBOLS.all? { |name| symbol?(handle, name) }

        new(path, handle)
      rescue Fiddle::DLError => e
        raise NativeError, "Cannot load the claricle native hub at #{path}: #{e.message}"
      end

      def self.symbol?(handle, name)
        !handle[name].nil?
      rescue Fiddle::DLError
        false
      end
      private_class_method :symbol?

      def initialize(path, handle)
        @path = path
        @abi_version = function(handle, "claricle_v1_abi_version", [], Fiddle::TYPE_INT)
        @convert = convert_function(handle)
        @formats_function = listing_function(handle, "claricle_v1_formats")
        @matrix_function = listing_function(handle, "claricle_v1_matrix")
        @free = function(handle, "claricle_v1_free", [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID)
        check_abi_version
      end

      # The ABI version the library was built with.
      def abi_version
        @abi_version.call
      end

      # The format names in wire-code order, as Symbols.
      def formats
        @formats ||= JSON.parse(call_listing(@formats_function)).map(&:to_sym)
      end

      # The supported conversion matrix: source Symbol -> target Symbols.
      def matrix
        @matrix ||= JSON.parse(call_listing(@matrix_function))
                        .transform_values { |targets| targets.map(&:to_sym) }
                        .transform_keys(&:to_sym)
      end

      # Converts `content` from hub format `from` to hub format `to`.
      # Answers `[bytes, meta]` where meta is the parsed success body
      # (`{"loss" => [{"code" => ..., "detail" => ...}]}`), raises {CallError}
      # for a nonzero status, and never leaks a native buffer.
      def convert(content, from:, to:)
        call_convert(content, format_code(from), format_code(to))
      end

      private

      def function(handle, name, args, ret)
        Fiddle::Function.new(handle[name], args, ret)
      end

      def convert_function(handle)
        function(handle, "claricle_v1_convert",
                 [Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T, Fiddle::TYPE_INT,
                  Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
                 Fiddle::TYPE_INT)
      end

      def listing_function(handle, name)
        function(handle, name, [Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
      end

      def check_abi_version
        version = abi_version
        return if version == 1

        raise NativeError,
              "claricle native hub ABI version mismatch at #{@path} " \
              "(expected 1, got #{version})"
      end

      def format_code(name)
        formats.each_with_index.to_h.fetch(name) do
          raise ArgumentError, "unknown hub format #{name.inspect}"
        end
      end

      # One call returning a JSON listing in a single ClaricleBuf.
      def call_listing(function)
        status, body = Buffers.listing(function, @free)
        check_status(status, body)
        body
      end

      def call_convert(content, from_code, to_code)
        status, bytes, meta =
          Buffers.convert(@convert, @free, content, from_code, to_code)
        check_status(status, meta)
        [bytes, parse_json(meta)]
      end

      # Maps a nonzero status onto the Ruby error the caller sees. The status
      # is authoritative; the JSON body only supplies the message.
      def check_status(status, body)
        return if status == STATUS_OK

        payload = parse_json(body)
        message = payload.is_a?(Hash) ? payload.fetch("message", nil) : nil
        message ||= "claricle native hub returned status #{status}"
        raise ArgumentError, message if status == STATUS_INVALID_ARGUMENT

        raise CallError.new(status, payload, message)
      end

      def parse_json(body)
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end
    end

    class << self
      # Path of the library that would be loaded, or nil.
      def library_path
        override = ENV.fetch(LIBRARY_ENV, nil)
        return (File.file?(override) ? override : nil) if override && !override.empty?

        packaged = packaged_path
        packaged if packaged && File.file?(packaged)
      end

      # Whether a loadable hub library exists in this Ractor. A file that
      # fails to load raises; a genuinely missing library — or a worker
      # Ractor, which cannot open one — answers false.
      def available?
        !library.nil?
      end

      # This Ractor's Library, or nil when none (or no hub family) exists.
      # The probe is CONTEXT, because a Fiddle handle cannot be shared —
      # each Ractor loads its own — and it runs in the main Ractor only
      # (see the module's Ractor contract). Specs use reset!.
      def library
        context = Claricle.context
        return context[LIBRARY_KEY] if context.key?(LIBRARY_KEY)

        context.store(LIBRARY_KEY, Ractor.current == Ractor.main ? open_library : nil)
      end

      # The format names the loaded hub library lists, or nil when unavailable.
      def formats
        library&.formats
      end

      # The loaded hub library's conversion matrix (source Symbol -> target
      # Symbols), or nil when unavailable.
      def matrix
        library&.matrix
      end

      # Forget this Ractor's probe (specs only).
      def reset!
        Claricle.context.delete(LIBRARY_KEY)
      end

      private

      # The hub library at the probed path, or nil when no file exists.
      def open_library
        path = library_path
        path.nil? ? nil : Library.open(path)
      end

      # The cdylib inside the installed eikogram-svg gem (platform gems ship
      # it at lib/eikogram/svg/native/).
      def packaged_path
        spec = eikogram_svg_spec
        return nil unless spec

        File.join(spec.full_gem_path, "lib", "eikogram", "svg", "native", library_filename)
      end

      def eikogram_svg_spec
        Gem.loaded_specs["eikogram-svg"] || Gem::Specification.find_by_name("eikogram-svg")
      rescue Gem::MissingSpecError
        nil
      end

      def library_filename
        case RbConfig::CONFIG["host_os"]
        when /darwin/ then "libclaricle_ffi.dylib"
        when /mswin|mingw/ then "claricle_ffi.dll"
        else "libclaricle_ffi.so"
        end
      end
    end

    private_constant :Library, :LIBRARY_ENV, :Buffers
  end
end
