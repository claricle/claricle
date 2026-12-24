# frozen_string_literal: true

require "timeout"

module Claricle
  # The two things a worker Ractor cannot do before Ruby 3.4, in one place:
  #
  # * `require` raises in a worker Ractor even for a feature the main
  #   Ractor already loaded -- RubyGems' activation monitor is unshareable,
  #   and under Bundler the patched Kernel#require is a Proc defined in the
  #   main Ractor. A worker on those rubies skips the lazy require and
  #   relies on the main Ractor having loaded the delegate first (the
  #   README's Ractor contract). From Ruby 3.4 on a worker requires the
  #   feature itself, as the main Ractor does.
  # * stdlib `Timeout.timeout` raises in a worker Ractor before Ruby 4.0
  #   (it lazily builds a timeout thread and memoizes it in a class ivar,
  #   `Timeout::State::GLOBAL_THREAD`). A worker on those rubies runs the
  #   block without the deadline rather than failing the conversion.
  module Compat
    # Ruby 3.4 made `require` usable inside a worker Ractor.
    WORKER_REQUIRE = (RUBY_VERSION.split(".").map(&:to_i) <=> [3, 4]) >= 0
    # Ruby 4.0 made Timeout Ractor-safe.
    WORKER_TIMEOUT = (RUBY_VERSION.split(".").map(&:to_i) <=> [4, 0]) >= 0

    module_function

    # `require feature`, skipped in a worker Ractor before Ruby 3.4.
    def require_delegate(feature)
      return if !WORKER_REQUIRE && Ractor.current != Ractor.main

      require feature
    end

    # `require` of +feature+ beside the file in +from+ (its `__dir__`),
    # skipped in a worker Ractor before Ruby 3.4.
    def require_delegate_relative(feature, from:)
      return if !WORKER_REQUIRE && Ractor.current != Ractor.main

      require File.expand_path(feature, from)
    end

    # `Timeout.timeout(seconds, &block)`; in a worker Ractor before Ruby
    # 4.0 the block runs undecorated.
    def timeout(seconds, &block)
      return block.call if !WORKER_TIMEOUT && Ractor.current != Ractor.main

      Timeout.timeout(seconds, &block)
    end
  end
  private_constant :Compat
end
