# frozen_string_literal: true

require "base64"
require "digest"
require "json"
require "lutaml/model"
require "time"

module Claricle
  module Models
    # A deterministic record of one conversion: what went in (format, digest,
    # size, optional basename), what came out, the lossiness verdict and loss
    # entries, and the tool that produced it. Nothing in it reads the clock --
    # `issued_at` is emitted only when the caller supplies it -- so two runs
    # over the same bytes serialize to byte-identical canonical JSON.
    #
    # The model lives under `Models` so it can subclass the private `Base`
    # lifecycle, then is re-published as `Claricle::Receipt` (see the end of
    # this file) and kept private under `Models`.
    class Receipt < Base
      SCHEMA = "claricle.receipt"
      SCHEMA_VERSION = 1
      TOOL_NAME = "claricle"
      SHA256_PATTERN = /\A[0-9a-f]{64}\z/
      FORMAT_PATTERN = /\A[a-z][a-z0-9_]*\z/
      private_constant :SCHEMA, :SCHEMA_VERSION, :TOOL_NAME, :SHA256_PATTERN, :FORMAT_PATTERN

      # Shared field checks: a digest must be 64 lowercase hex digits, a byte
      # size a non-negative Integer the caller actually supplied (hence the
      # uncoerced integer attribute), and a format a lowercase name.
      module FieldChecks
        private

        def validate_format_field(name)
          value = public_send(name)
          return if value.is_a?(::String) && FORMAT_PATTERN.match?(value)

          refuse(name, "a lowercase format name", value.inspect)
        end

        def validate_sha256_field(name)
          value = public_send(name)
          return if value.is_a?(::String) && SHA256_PATTERN.match?(value)

          refuse(name, "a lowercase hex sha256 digest", value.inspect)
        end

        def validate_byte_size_field(name)
          value = public_send(name)
          return if value.is_a?(::Integer) && !value.negative?

          refuse(name, "a non-negative integer", value.inspect)
        end
      end
      private_constant :FieldChecks

      class Tool < Base
        attribute :name, :string, required: true
        attribute :version, :string, required: true

        key_value do
          map "name", to: :name
          map "version", to: :version
        end

        private

        def validate_types
          super
          %i[name version].each do |field|
            value = public_send(field)
            refuse(field, "a non-empty string", value.inspect) if value.nil? || value.empty?
          end
        end
      end
      private_constant :Tool

      class Source < Base
        include FieldChecks

        attribute :format, :string, required: true
        attribute :sha256, :string, required: true
        attribute :byte_size, UncoercedInteger, required: true
        attribute :path, :string

        key_value do
          map "format", to: :format
          map "sha256", to: :sha256
          map "byte_size", to: :byte_size
          map "path", to: :path
        end

        private

        def validate_types
          super
          validate_format_field(:format)
          validate_sha256_field(:sha256)
          validate_byte_size_field(:byte_size)
        end
      end
      private_constant :Source

      class Target < Base
        include FieldChecks

        attribute :format, :string, required: true
        attribute :sha256, :string, required: true
        attribute :byte_size, UncoercedInteger, required: true

        key_value do
          map "format", to: :format
          map "sha256", to: :sha256
          map "byte_size", to: :byte_size
        end

        private

        def validate_types
          super
          validate_format_field(:format)
          validate_sha256_field(:sha256)
          validate_byte_size_field(:byte_size)
        end
      end
      private_constant :Target

      class LossEntry < Base
        attribute :code, :string, required: true
        attribute :detail, :string

        key_value do
          map "code", to: :code
          map "detail", to: :detail
        end

        private

        def validate_types
          super
          refuse(:code, "a non-empty string", code.inspect) if code.nil? || code.empty?
        end
      end
      private_constant :LossEntry

      # An ISO 8601 timestamp with an explicit UTC offset. A String is kept
      # exactly as the caller wrote it; a Time is normalised to UTC. A
      # timestamp without a zone is refused: its meaning would depend on the
      # machine's local time, which a deterministic receipt cannot carry.
      class Timestamp < Lutaml::Model::Type::String
        ISO8601 = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\z/
        private_constant :ISO8601

        def self.cast(value, _options = {})
          return value if Lutaml::Model::Utils.uninitialized?(value)
          return nil if value.nil?

          canonical(value)
        end

        def self.serialize(value)
          cast(value)
        end

        def self.canonical(value)
          return utc_string(value) if value.is_a?(::Time)
          return ::String.new(value) if zoned_string?(value)

          raise Lutaml::Model::ValidationError,
                [TypeError.new("issued_at expects an ISO 8601 timestamp with a UTC offset, " \
                               "got #{value.inspect}")]
        end

        def self.zoned_string?(value)
          return false unless value.is_a?(::String) && ISO8601.match?(value)

          ::Time.iso8601(value)
          true
        rescue ArgumentError
          false
        end
        private_class_method :zoned_string?

        def self.utc_string(time)
          utc = time.getutc
          utc.nsec.zero? ? utc.iso8601 : utc.iso8601(9)
        end
        private_class_method :utc_string
      end
      private_constant :Timestamp

      # An optional Ed25519 signature (RFC 8032, deterministic) over the
      # canonical bytes of the unsigned receipt. OpenSSL is the standard
      # library, loaded lazily so unsigned receipts never need it.
      class Signature < Base
        ALGORITHM = "ed25519"
        BYTE_SIZE = 64
        attribute :alg, :string, required: true, values: [ALGORITHM]
        attribute :value, :string, required: true

        key_value do
          map "alg", to: :alg
          map "value", to: :value
        end

        private

        def validate_types
          super
          bytes = begin
            Base64.strict_decode64(value)
          rescue ArgumentError
            nil
          end
          return if bytes && bytes.bytesize == BYTE_SIZE

          refuse(:value, "a base64-encoded #{BYTE_SIZE}-byte Ed25519 signature", value.inspect)
        end
      end
      private_constant :Signature

      # All OpenSSL contact lives here, behind a private constant, so the
      # library keeps working on a Ruby built without OpenSSL until signing
      # or signature checking is actually asked for.
      module Signing
        OID = "ED25519"
        private_constant :OID

        module_function

        def key(material, operation:)
          require "openssl"
          key = material.is_a?(::String) ? OpenSSL::PKey.read(material) : material
          unless key.is_a?(OpenSSL::PKey::PKey) && key.oid == OID
            raise InvocationError, "receipt #{operation} key must be an Ed25519 key"
          end

          key
        rescue OpenSSL::OpenSSLError, ArgumentError => e
          raise InvocationError, "receipt #{operation} key is not usable: #{e.message}"
        end

        def sign(key, payload)
          key.sign(nil, payload)
        rescue OpenSSL::OpenSSLError => e
          raise InvocationError, "receipt could not be signed: #{e.message}"
        end

        def verify(key, signature, payload)
          key.verify(nil, signature, payload)
        rescue OpenSSL::OpenSSLError => e
          raise InvocationError, "receipt signature could not be checked: #{e.message}"
        end
      end
      private_constant :Signing

      # The result of verifying a receipt against output bytes: whether it is
      # valid, the parsed receipt (nil when the JSON or schema did not
      # validate), and every reason it failed.
      Verification = Data.define(:receipt, :errors) do
        def valid?
          errors.empty?
        end
      end

      # Construction lives in its own namespace so the model class stays a
      # readable declaration. `build` is the keyword list a caller reads;
      # the rest are helpers for its field groups.
      module Builder
        module_function

        def build(source_format:, source_bytes:, target_format:, target_bytes:, lossiness:, # rubocop:disable Metrics/ParameterLists
                  loss: nil, source_path: nil, issued_at: nil)
          require_bytes!(source_bytes, :source_bytes)
          require_bytes!(target_bytes, :target_bytes)
          Receipt.new(
            schema: SCHEMA, schema_version: SCHEMA_VERSION,
            tool: Tool.new(name: TOOL_NAME, version: Claricle::VERSION),
            source: source_section(source_format, source_bytes, source_path),
            target: target_section(target_format, target_bytes),
            lossiness: lossiness.to_s, loss: loss_entries(loss), issued_at: issued_at
          )
        end

        def source_section(format, bytes, path)
          Source.new(format: format_name(format), sha256: hexdigest(bytes),
                     byte_size: bytes.bytesize, path: basename_of(path))
        end

        def target_section(format, bytes)
          Target.new(format: format_name(format), sha256: hexdigest(bytes),
                     byte_size: bytes.bytesize)
        end

        def hexdigest(bytes)
          Digest::SHA256.hexdigest(bytes)
        end

        def loss_entries(loss)
          return [] if loss.nil?
          raise ArgumentError, "loss expects an Array of Hashes, got #{loss.class}" unless loss.is_a?(::Array)

          loss.map { |entry| loss_entry(entry) }
        end

        def loss_entry(entry)
          raise ArgumentError, "loss entries expect Hashes, got #{entry.class}" unless entry.is_a?(::Hash)

          { "code" => field(entry, "code"), "detail" => field(entry, "detail") }.compact
        end

        def field(entry, name)
          entry.key?(name) ? entry[name] : entry[name.to_sym]
        end

        def format_name(value)
          value.to_s.downcase
        end

        def basename_of(path)
          return nil if path.nil?

          name = File.basename(File.path(path))
          name.empty? ? nil : name
        end

        def require_bytes!(value, field)
          return if value.is_a?(::String)

          raise ArgumentError, "#{field} expects a String, got #{value.class}"
        end
      end
      private_constant :Builder

      # Verification against output bytes: untrusted receipt JSON is data,
      # so every parse/schema failure becomes an error entry rather than an
      # exception. `verify_key` is the only input allowed to raise: an
      # unusable key is a caller's mistake (InvocationError), not a verdict.
      module Verifier
        module_function

        def verify(receipt_json, output_bytes, verify_key: nil)
          raise ArgumentError, "receipt_json must be a String" unless receipt_json.is_a?(::String)
          raise ArgumentError, "output_bytes must be a String" unless output_bytes.is_a?(::String)

          errors = []
          receipt = parse(receipt_json, errors)
          return Verification.new(nil, errors.freeze) if receipt.nil?

          check_signature(receipt, verify_key, errors)
          check_output(receipt, output_bytes, errors)
          Verification.new(receipt, errors.freeze)
        end

        def parse(receipt_json, errors)
          parsed = Receipt.from_json(receipt_json)
          unless parsed.is_a?(Receipt)
            errors << "invalid receipt: expected a JSON object"
            return nil
          end

          parsed
        rescue StandardError => e
          errors << "invalid receipt: #{e.message.lines.first.to_s.strip}"
          nil
        end

        def check_output(receipt, output_bytes, errors)
          check_digest(receipt.target, output_bytes, errors)
          check_format(receipt, output_bytes, errors)
        end

        def check_digest(target, output_bytes, errors)
          digest = Digest::SHA256.hexdigest(output_bytes)
          unless digest == target.sha256
            errors << "output sha256 does not match receipt: expected #{target.sha256}, got #{digest}"
          end
          return if output_bytes.bytesize == target.byte_size

          errors << "output byte size does not match receipt: expected #{target.byte_size}, " \
                    "got #{output_bytes.bytesize}"
        end

        # Every converted output is a recognised format, except QR whose
        # canonical bytes are a PNG (README: "QR's canonical bytes are a PNG
        # rendering"), so that one pair is accepted.
        def check_format(receipt, output_bytes, errors)
          expected = receipt.target.format == "qr" ? "png" : receipt.target.format
          detected = Detector.detect(output_bytes)
          return if detected.to_s == expected

          errors << "output format does not match receipt: expected #{receipt.target.format}, " \
                    "detected #{detected}"
        rescue UnknownFormat
          errors << "output bytes match no known format"
        end

        def check_signature(receipt, verify_key, errors)
          return check_signature_required(receipt, errors) if verify_key.nil?
          return errors << "receipt is not signed" unless receipt.signed?

          key = Signing.key(verify_key, operation: :verify)
          signature = Base64.strict_decode64(receipt.signature.value)
          return if Signing.verify(key, signature, receipt.unsigned.to_json)

          errors << "receipt signature does not verify"
        end

        def check_signature_required(receipt, errors)
          errors << "receipt is signed; a verification key is required" if receipt.signed?
        end
      end
      private_constant :Verifier

      attribute :schema, :string, required: true
      attribute :schema_version, UncoercedInteger, required: true
      attribute :tool, Tool, required: true
      attribute :source, Source, required: true
      attribute :target, Target, required: true
      attribute :lossiness, :string, values: Conversion::LOSSINESS_LEVELS, required: true
      attribute :loss, LossEntry, collection: true
      attribute :issued_at, Timestamp
      attribute :signature, Signature

      key_value do
        map "schema", to: :schema
        map "schema_version", to: :schema_version
        map "tool", to: :tool
        map "source", to: :source
        map "target", to: :target
        map "lossiness", to: :lossiness
        map "loss", to: :loss, render_empty: true
        map "issued_at", to: :issued_at
        map "signature", to: :signature
      end

      def self.build(source_format:, source_bytes:, target_format:, target_bytes:, # rubocop:disable Metrics/ParameterLists
                     lossiness:, loss: nil, source_path: nil, issued_at: nil)
        Builder.build(source_format: source_format, source_bytes: source_bytes,
                      target_format: target_format, target_bytes: target_bytes,
                      lossiness: lossiness, loss: loss, source_path: source_path,
                      issued_at: issued_at)
      end

      # Verifies `output_bytes` against a receipt's JSON. Returns a
      # `Receipt::Verification` carrying every error found: bad JSON or
      # schema, hash/size mismatch, format mismatch, and signature errors
      # when `verify_key` is supplied (or when a signed receipt arrives
      # without one).
      def self.verify(receipt_json, output_bytes, verify_key: nil)
        Verifier.verify(receipt_json, output_bytes, verify_key: verify_key)
      end

      # The canonical bytes that a signature covers: the same receipt without
      # its signature field, serialized by the framework.
      def unsigned
        self.class.new(**unsigned_attributes)
      end

      def signed?
        !signature.nil?
      end

      # Signs the receipt with an Ed25519 private key (an OpenSSL::PKey or a
      # PEM String) and returns the signed copy. The signature value is
      # deterministic for the same key and payload.
      def sign(private_key)
        key = Signing.key(private_key, operation: :sign)
        signature = Signing.sign(key, unsigned.to_json)
        self.class.new(
          **unsigned_attributes,
          signature: Signature.new(alg: Signature::ALGORITHM,
                                   value: Base64.strict_encode64(signature))
        )
      end

      private

      def unsigned_attributes
        { schema: schema, schema_version: schema_version, tool: tool, source: source,
          target: target, lossiness: lossiness, loss: loss, issued_at: issued_at }
      end

      def normalize
        self.loss = [] if loss.nil?
      end

      def validate_types
        super
        refuse(:schema, "the receipt schema #{SCHEMA.inspect}", schema.inspect) unless schema == SCHEMA
        return if schema_version.is_a?(::Integer) && schema_version == SCHEMA_VERSION

        refuse(:schema_version, "receipt schema version #{SCHEMA_VERSION}", schema_version.inspect)
      end

      def nested_models
        [tool, source, target, *loss].compact
      end
    end
  end

  # The public name. The model is defined under Models so it can inherit the
  # private Base lifecycle; Models::Receipt stays private.
  Receipt = Models::Receipt
  Models.private_constant(:Receipt)
end
