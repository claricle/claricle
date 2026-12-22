# frozen_string_literal: true

module Claricle
  module Emfsvg
    module SpecSupport
      # Text records using the committed EMF header and the recovery cases
      # from invalid_text_encoding_spec.
      class OutputInputs
        TOKENS = ["a", "Z", "0", " ", "<", ">", "&", '"', "'", "]]>", "é", "😀"].freeze

        def initialize(seed)
          @random = Random.new(seed)
          fixture = File.binread(File.expand_path("../fixtures/image1.emf", __dir__))
          @header = fixture.byteslice(0, fixture.unpack1("@4V"))
        end

        def next_case(prefix: "")
          text = prefix + Array.new(@random.rand(1..64)) { TOKENS.fetch(@random.rand(TOKENS.length)) }.join
          kind = @random.rand(2).zero? ? :ext_text : :small_text
          namespace = @random.rand(2).zero? ? nil : "svg"
          [build(text, kind: kind), text, kind, namespace]
        end

        def next_damaged_text
          bytes, text, kind, namespace = next_case(prefix: "?")
          # Replace just the leading code unit. The suffix always starts at a
          # character boundary, so it cannot complete a surrogate pair here.
          offset = @header.bytesize + (kind == :small_text ? 36 : 76)
          bytes[offset, 2] = [@random.rand(2).zero? ? 0xDF54 : 0xD800].pack("v")
          [bytes, text, kind, namespace]
        end

        def build(text, kind:)
          encoded = text.encode("UTF-16LE").b
          count = encoded.bytesize / 2
          prefix = if kind == :small_text
                     [108, 0, 0, 0, count, 0x100, 1].pack("V2l<2V3") + [1.0, 1.0].pack("e2")
                   else
                     [84, 0, 0, 0, 10, 10, 1].pack("V2l<4V") + [1.0, 1.0].pack("e2") +
                       [0, 0, count, 76, 0, 0, 0, 10, 10, 0].pack("l<2V3l<4V")
                   end
          record = prefix + encoded
          record << ("\0" * ((-record.bytesize) % 4))
          record[4, 4] = [record.bytesize].pack("V")
          bytes = @header + record + [14, 20, 0, 0, 20].pack("V*")
          bytes[48, 8] = [bytes.bytesize, 3].pack("V2")
          bytes
        end
      end
    end
  end
end
