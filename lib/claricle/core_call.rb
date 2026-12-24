# frozen_string_literal: true

module Claricle
  # Calls a core reader on a receiver without dispatching a virtual method
  # to it: an exception, a BasicObject or a subclass may override `class`,
  # `is_a?`, `encode` or `dup`, and the validation and diagnostic paths
  # must still see the core answer.
  #
  # No UnboundMethod is kept at class level (the earlier `CLASS_OF`-style
  # constants): an UnboundMethod is unshareable, Ruby 3.3 cannot make it
  # shareable, and a worker Ractor reading the constant raised
  # Ractor::IsolationError before any Image path was reached. The reader is
  # taken from the core class on each call, which is the same object in
  # every Ractor. Private: an implementation detail of the gem's own
  # validation and diagnostic paths, not part of the public surface.
  module CoreCall
    module_function

    def call(owner, name, receiver, *, &)
      owner.instance_method(name).bind_call(receiver, *, &)
    end
  end
  private_constant :CoreCall
end
