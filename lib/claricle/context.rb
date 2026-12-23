# frozen_string_literal: true

module Claricle
  # The gem's per-Ractor state.
  #
  # Every piece of module- and class-level state in claricle is one of
  # exactly two things (the Context architecture):
  #
  # GLOBAL READ-ONLY:: built once -- at require, or seeded on first use in
  #                   the main Ractor -- then deep-frozen with
  #                   +Ractor.make_shareable+ and shared with every Ractor.
  #                   Never written again; a later write is a bug.
  # CONTEXT::          per Ractor, and never shared unless explicitly
  #                   useful and safe. That is what this class holds: one
  #                   named slot per piece of per-run state, built by the
  #                   Ractor that first asks for it.
  #
  # Anything else is forbidden: a worker Ractor that touches a class-level
  # instance variable or an unshareable constant raises
  # +Ractor::IsolationError+, and a shared registry that registration
  # mutates is worse still -- it works in the main Ractor and silently
  # nowhere else. So a cursor, a bounded memo, a registry that registration
  # mutates, all belong in a slot:
  #
  #   Claricle.context.fetch(:slot_name) { build_it }
  #
  # On Ruby 3.4+ a slot lives for the whole Ractor, and every thread and
  # fiber of that Ractor shares it -- which is why a slot several threads may
  # fill at once locks itself. On 3.3 the fallback is fiber-local, so a slot
  # is narrower there, but the guarantee is the same either way: no Ractor
  # reaches another's slot.
  #
  # Keys are Symbols (Ractor-local storage takes a Symbol or a String) and
  # belong to the code that owns the slot, so name them after it.
  class Context
    STORE_KEY = :claricle_context
    private_constant :STORE_KEY

    class << self
      # The Context of the Ractor making the call.
      def current
        local_store[STORE_KEY] ||= new
      end

      private

      # `Ractor.current[]` is Ruby 3.4+. `Thread.current[]` is the pre-3.4
      # fallback: fiber-local, so a slot is per fiber there rather than per
      # Ractor.
      def local_store
        Ractor.current.respond_to?(:[]) ? Ractor.current : Thread.current
      end
    end

    # The value in +key+'s slot, building it with the block the first time
    # this Ractor asks. The block runs at most once per Ractor, so what it
    # returns is that Ractor's alone and may be freely mutable.
    #
    # A slot whose value may be nil cannot use this -- a nil or false value
    # runs the block again. Ask +key?+, read +[]+ and call +store+ instead.
    def fetch(key)
      slots[key] ||= yield
    end

    # The value in +key+'s slot, or nil when this Ractor has not filled it.
    def [](key)
      slots[key]
    end

    # Whether this Ractor has already filled +key+'s slot.
    def key?(key)
      slots.key?(key)
    end

    # Fill +key+'s slot in this Ractor only.
    def store(key, value)
      slots[key] = value
    end

    # Forget +key+'s slot in this Ractor only.
    def delete(key)
      slots.delete(key)
    end

    # A frozen, shareable handle for an object that every Ractor builds for
    # itself.
    #
    # A constant can hold the handle -- every Ractor reads the same object,
    # which is what lets a default registry be referred to by name, or
    # compared with +equal?+ -- while the object it hands out is CONTEXT:
    # +builder.new(defaults)+ runs once per Ractor, in the Ractor that asks.
    #
    # The handle holds a Symbol, a class and the +defaults+ it was given, so
    # all three must be shareable for the handle to be.
    class PerRactor
      def initialize(key, builder, defaults)
        @key = key
        @builder = builder
        @defaults = defaults
        freeze
      end

      # Whether this Ractor has built its object yet.
      def built?
        Claricle.context.key?(@key)
      end

      # Builds this Ractor's object if it has not already. Returns self, so a
      # caller can hand the handle on.
      def build!
        object
        self
      end

      # This Ractor's object.
      def object
        Claricle.context.fetch(@key) { @builder.new(@defaults) }
      end
    end

    private

    def slots
      @slots ||= {}
    end
  end

  class << self
    # The Context of the Ractor making the call: where per-Ractor state
    # lives. See {Claricle::Context}.
    def context
      Context.current
    end
  end
end
