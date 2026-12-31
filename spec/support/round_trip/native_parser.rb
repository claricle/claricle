# frozen_string_literal: true

module RoundTrip
  # Selects the upstream native engine explicitly, never the Ruby default.
  module NativeParser
    def self.unavailability_reason
      unless Eikogram::Ps::Source.const_defined?(:NativeEngine)
        gem = Gem.loaded_specs.fetch("eikogram-ps")
        return "eikogram-ps #{gem.version} at #{gem.full_gem_path} lacks " \
               "eikogram/ps/source/native_engine.rb and Source.parse(engine: :native)"
      end

      call("")
      nil
    rescue Eikogram::Ps::NativeEngineUnavailable => e
      e.message
    end

    def self.call(source)
      Eikogram::Ps::Source.parse(source, engine: :native)
    end
  end
end
