# frozen_string_literal: true

require "fiddle"
require "fiddle/struct"
require "json"
require "rbconfig"

module Claricle
  module Emfsvg
    # Loads the eikogram-ffi cdylib (the EMF -> VIM -> SVG conversion's native
    # render engine, eikogram/eikogram-emf-ruby#91) and calls its entry points.
    #
    # The shared library is looked up in this order:
    #   1. ENV["EMFSVG_NATIVE_LIB"] — exact file path; when set, nothing else
    #      is searched.
    #   2. lib/claricle/emfsvg/native/ inside an installed platform gem (precompiled,
    #      no compile at install).
    #   3. ../vectory/vectory-rs/target/release, then .../debug — the org's
    #      co-checkout convention (the conversion lives in the vectory-rs
    #      workspace; claricle repos sit side by side).
    #
    # A missing library is NOT an error: {Claricle::Emfsvg::Runtime} falls back to the
    # Ruby lane in `auto` mode. A library that exists but fails to load raises
    # {Native::NativeError} — a present-but-broken engine never silently
    # switches (the etassia#491 law).
    #
    # Binding decision (vectory-rs/crates/eikogram-ffi/README.md): Fiddle +
    # cdylib with caller-allocated output buffers — zero runtime gem
    # dependencies, the svgpng-precedent convention, one binding style with
    # the parse lane (Eikogram::Emf::Native) and the vectory engine (Vectory::Native).
    module Native
      LIBRARY_ENV = "EMFSVG_NATIVE_LIB"
      # GLOBAL READ-ONLY: where the engine may live, deep-frozen and shared
      # with every Ractor. The probe that walks these directories is CONTEXT
      # (see +library+): the +Fiddle::Handle+ it opens cannot be shared, so
      # every Ractor opens its own.
      REPO_ROOT = Ractor.make_shareable(File.expand_path("../../..", __dir__))
      PACKAGED_DIR = Ractor.make_shareable(File.join(__dir__, "native"))
      SEARCH_DIRS = Ractor.make_shareable(
        [
          PACKAGED_DIR,
          File.join(REPO_ROOT, "..", "vectory", "vectory-rs", "target", "release"),
          File.join(REPO_ROOT, "..", "vectory", "vectory-rs", "target", "debug")
        ]
      )

      # The engine's per-platform file name, resolved once here: the platform
      # does not change per Ractor, and +RbConfig::CONFIG+ -- an unshareable
      # table -- cannot be read from a worker at all.
      LIBRARY_FILENAME = Ractor.make_shareable(
        case RbConfig::CONFIG["host_os"]
        when /darwin/ then "libeikogram_ffi.dylib"
        when /mswin|mingw/ then "eikogram_ffi.dll"
        else "libeikogram_ffi.so"
        end
      )

      # The engine is demanded but nothing loadable exists. Named, never a
      # silent switch.
      class Unavailable < LoadError; end

      # The library exists but its ABI failed to load, or a call failed at the
      # ABI boundary (bad status, bad JSON body).
      class NativeError < ::Claricle::Emfsvg::Error; end

      # Opens one cdylib and owns its entry points.
      class Library
        # Mirrors `struct EikogramBuf` in vectory-rs/crates/eikogram-ffi
        # (caller-allocated: pointer + length).
        BUF = Fiddle::CStructBuilder.create(Fiddle::CStruct,
                                            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T],
                                            %w[ptr len]).freeze

        STATUS_OK = 0
        STATUS_INVALID_ARGUMENT = 1
        STATUS_PARSING = 2
        STATUS_RENDER = 3
        STATUS_SERIALIZE = 4

        # The JSON body's "class" names map to these Ruby constructors. A
        # class maps to `klass, message`; an object answers +#call+ with the
        # parsed body (the resource-limit error carries its keyword fields,
        # snapshot-v4).
        #
        # GLOBAL READ-ONLY: built here, deep-frozen, shared with every
        # Ractor. The resource-limit mapping is an object rather than a
        # lambda -- a Proc cannot be shared between Ractors.
        class ResourceLimitErrorFactory
          def call(info)
            limit = info.fetch("limit", 0)
            ::Claricle::Emfsvg::ResourceLimitError.new(
              resource: info.fetch("resource", "record_count").to_sym,
              limit: limit,
              actual: info.fetch("actual") { limit }
            )
          end
        end

        ERROR_CLASSES = Ractor.make_shareable(
          {
            "ParseError" => ::Claricle::Emfsvg::ParseError,
            "RenderError" => ::Claricle::Emfsvg::RenderError,
            "ResourceLimitError" => ResourceLimitErrorFactory.new
          }
        )

        attr_reader :path

        def initialize(path)
          @path = path
          @handle = Fiddle::Handle.new(path, Fiddle::RTLD_NOW)
          @abi_version = Fiddle::Function.new(@handle["eikogram_v1_abi_version"],
                                              [], Fiddle::TYPE_INT)
          @render = Fiddle::Function.new(@handle["eikogram_v1_render_emf"],
                                         [Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T,
                                          Fiddle::TYPE_VOIDP],
                                         Fiddle::TYPE_INT)
          @free = Fiddle::Function.new(@handle["eikogram_v1_free"],
                                       [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID)
          check_abi_version
        rescue Fiddle::DLError => e
          raise NativeError, "Cannot load the emfsvg native engine at #{path}: #{e.message}"
        end

        # The ABI version the library was built with.
        def abi_version
          @abi_version.call
        end

        # EMF metafile bytes -> the emfsvg renderer's SVG bytes.
        def render_emf(content)
          buffers([content]) do |pointers, out|
            copy(out, @render.call(pointers[0], pointers[0].size, out.to_ptr))
          end
        end

        private

        def check_abi_version
          version = abi_version
          return if version == 1

          raise NativeError,
                "emfsvg native engine ABI version mismatch at #{@path} " \
                "(expected 1, got #{version})"
        end

        # One call owns its buffers until the output copy completes: the input
        # pointers and the output descriptor are released on every exit path,
        # with the native buffer freed first (the svgpng discipline).
        def buffers(contents)
          session = CallBuffers.new(contents)
          yield session.input_pointers, session.output
        ensure
          session&.release(@free)
        end

        # The allocations and their release order for one ABI call.
        class CallBuffers
          attr_reader :input_pointers, :output

          def initialize(contents)
            @owned = []
            @input_pointers = contents.map { |content| own_bytes(content) }
            @output = BUF.malloc(Fiddle::RUBY_FREE)
            @output.to_ptr[0, BUF.size] = "\0".b * BUF.size
          end

          # Native buffer first, then the Ruby-owned allocations.
          def release(free_function)
            free_function&.call(output.to_ptr)
            output.to_ptr.call_free
            @owned.each(&:call_free)
          end

          private

          def own_bytes(content)
            bytes = content.to_s.b
            pointer = Fiddle::Pointer.malloc([bytes.bytesize, 1].max, Fiddle::RUBY_FREE)
            pointer[0, bytes.bytesize] = bytes
            @owned << pointer
            pointer
          end
        end

        # Copies the result out, then maps a nonzero status (a JSON error body
        # naming the Ruby class) to the named error. Never falls back here:
        # error mapping is the caller's ({Claricle::Emfsvg::Runtime}) decision.
        def copy(out, status)
          body = out.ptr.null? ? "".b : out.ptr[0, out.len].b
          return body if status == STATUS_OK

          raise_native_status(status, body)
        end

        def raise_native_status(status, body)
          info = parse_error_body(status, body)
          if info.is_a?(Hash)
            mapped = ERROR_CLASSES.fetch(info["class"], NativeError)
            raise mapped.is_a?(Class) ? mapped : mapped.call(info), info["message"].to_s
          end

          raise NativeError, "emfsvg native engine returned status #{status}: #{body}"
        end

        def parse_error_body(status, body)
          return nil unless [STATUS_INVALID_ARGUMENT, STATUS_PARSING,
                             STATUS_RENDER, STATUS_SERIALIZE].include?(status)

          JSON.parse(body)
        rescue JSON::ParserError
          nil
        end
      end

      class << self
        # The Context slot holding the calling Ractor's probe.
        LIBRARY_KEY = :emfsvg_native_library
        private_constant :LIBRARY_KEY

        # Path of the library that would be loaded, or nil.
        def library_path
          override = ENV.fetch(LIBRARY_ENV, nil)
          return (File.file?(override) ? override : nil) if override && !override.empty?

          SEARCH_DIRS.map { |dir| File.join(dir, LIBRARY_FILENAME) }.find { |path| File.file?(path) }
        end

        # Whether a loadable library exists in this process. A file that fails
        # to load raises; only a genuinely missing library answers false. The
        # probe opens the library through +Fiddle::Handle+, which is
        # Ractor-unsafe (dlopen raises Ractor::UnsafeError in a worker), so
        # the engine exists in the main Ractor only: a worker Ractor answers
        # false and {Claricle::Emfsvg::Runtime}'s `auto` mode runs the Ruby
        # lane there.
        def available?
          return false unless Claricle::Emfsvg.main_ractor?
          return false if library_path.nil?

          !library.nil?
        end

        # The Library of the calling Ractor, or nil when no library file
        # exists or the caller is not the main Ractor (the Fiddle probe is
        # main-Ractor-only, see +available?+). CONTEXT: probed once per
        # Ractor, because the answer -- a +Fiddle::Handle+ and its entry
        # points -- cannot be shared, and a class-level memo could not be
        # filled from a worker at all (specs use reset!).
        def library
          return nil unless Claricle::Emfsvg.main_ractor?
          return Claricle.context[LIBRARY_KEY] if Claricle.context.key?(LIBRARY_KEY)

          path = library_path
          store_library(path.nil? ? nil : Library.new(path))
        rescue Fiddle::DLError => e
          raise NativeError, "emfsvg native engine failed to load: #{e.message}"
        end

        # Forget the calling Ractor's probe (specs only).
        def reset!
          Claricle.context.delete(LIBRARY_KEY)
        end

        private

        # A nil probe is an answer, not an absent one, so the slot is filled
        # through +store+ rather than +fetch+.
        def store_library(library)
          Claricle.context.store(LIBRARY_KEY, library)
        end
      end
    end
  end
end
