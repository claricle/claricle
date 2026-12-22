# frozen_string_literal: true

module Claricle
  module Emfsvg
    module SpecSupport
      class FixtureMutations
        OPERATIONS = %i[flip insert delete truncate].freeze

        def initialize(fixture, seed)
          @fixture = fixture.b.freeze
          @random = Random.new(seed)
          @operations = []
        end

        def next_case
          # Shuffle in groups so even short runs exercise every mutation kind.
          @operations = OPERATIONS.shuffle(random: @random) if @operations.empty?
          operation = @operations.pop
          bytes = @fixture.dup
          offset = @random.rand(operation == :insert ? 0..bytes.bytesize : 0...bytes.bytesize)
          case operation
          when :flip
            bytes.setbyte(offset, bytes.getbyte(offset) ^ (1 << @random.rand(8)))
          when :insert
            bytes.insert(offset, @random.bytes(@random.rand(1..16)))
          when :delete
            bytes.slice!(offset, @random.rand(1..[16, bytes.bytesize - offset].min))
          when :truncate
            bytes = bytes.byteslice(0, offset)
          end
          { bytes: bytes, operation: operation, offset: offset }
        end
      end
    end
  end
end
