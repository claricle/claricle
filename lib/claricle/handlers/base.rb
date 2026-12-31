# frozen_string_literal: true

require_relative "../errors"
require_relative "../models/inspection"
require_relative "../models/issue"
require_relative "extension_points"

module Claricle
  module Handlers
    # A handler declares the formats it owns and implements the operations
    # it supports. Anything it does not implement raises, naming what was
    # asked for, so an unfinished handler says so rather than returning nil.
    class Base
      include ExtensionPoints

      # Each operation, mapped to the method a handler overrides to
      # support it. The names are the vocabulary of the public API; the
      # CLI happens to print them, but does not own them.
      OPERATIONS = {
        inspect: :inspection,
        conform: :conformance_report,
        convert: :convert,
        repair: :repair
      }.freeze
      private_constant :OPERATIONS

      class << self
        # The declarations below are GLOBAL READ-ONLY: each is set once, in a
        # class body at require time, into a frozen array of Symbols, and a
        # second declaration is refused. So every Ractor reads the same
        # value and nothing writes again -- which is what lets
        # `Registry.formats` and friends answer from any Ractor.

        # One declaration per handler, refused on a second call. The
        # registry derives a frozen map at load, so a later redeclaration
        # would leave the two disagreeing about who owns a format --
        # measured: after `Png.formats(:svg)` the registry still answered
        # :png while the handler claimed :svg.
        #
        # What this refuses is a change of mind, not a late first
        # declaration. A class that has declared nothing by the time
        # registry.rb reads the list owns nothing in the map, and
        # declaring afterwards leaves it claiming a format the registry
        # does not route. No handler does that -- the declaration sits in
        # the class body, which has run before the list is read -- so the
        # guarantee here is "no take-backs", not "the two can never
        # disagree".
        def formats(*symbols)
          raise Error, "#{self} already declared formats #{@formats.inspect}" if @formats

          # Symbols only. The registry keys its map on these and sorts the
          # keys for `Registry.formats`, so one String among them is not a
          # near miss -- measured: after `formats "png", :svg` the sort
          # raises `comparison of String with :svg failed`, and
          # `handler_for(:png)` calls :png unsupported. Refused where the
          # typo is rather than at the first call that trips over it.
          bad = symbols.grep_v(Symbol)
          raise Error, "#{self} declared non-Symbol formats #{bad.inspect}" if bad.any?

          @formats = symbols.freeze
        end

        def supported_formats
          @formats || [].freeze
        end

        # The profile names this handler's conform operation accepts, in
        # the order the format's own spec ranks them, so the FIRST is what
        # a plain `conform` runs. Declared rather than derived, unlike
        # `capabilities` below: a profile is a name in a delegate's own
        # vocabulary, and nothing in the handler's method list says which
        # names those are.
        #
        # Refused twice over on the same grounds as `formats` -- no
        # take-backs, and Symbols only, because `Registry.profiles_for`
        # sorts these and one String among them raises on comparison
        # rather than at the typo.
        def profiles(*symbols)
          raise Error, "#{self} already declared profiles #{@profiles.inspect}" if @profiles

          bad = symbols.grep_v(Symbol)
          raise Error, "#{self} declared non-Symbol profiles #{bad.inspect}" if bad.any?

          @profiles = symbols.freeze
        end

        # Empty means "this format has no profiles", which is a real
        # answer and not a gap: PNG conformance is one fixed requirement
        # set, so there is nothing to choose between.
        def supported_profiles
          @profiles || [].freeze
        end

        # nil means this profile takes no separate level. Handlers with
        # level-bearing profiles override this with their accepted names.
        def levels_for(_profile)
          nil
        end

        # A handler's convert target list, declared the same way `formats`
        # is and for the same reason: two calls would let a handler change
        # its mind about what it converts to, and the registry would have
        # no way to notice. Kept as its own declaration rather than derived
        # from overriding `convert` -- a handler can convert to several
        # targets through one method, and `capabilities` already answers
        # the yes/no question from whether `convert` is overridden at all.
        def convert_to(*symbols)
          raise Error, "#{self} already declared convert targets #{@convert_targets.inspect}" if @convert_targets

          bad = symbols.grep_v(Symbol)
          raise Error, "#{self} declared non-Symbol convert targets #{bad.inspect}" if bad.any?

          @convert_targets = symbols.freeze
        end

        def convert_targets
          @convert_targets || [].freeze
        end

        # Derived, never declared. A declaration is a second place to say
        # what the code already says, and it can advertise an operation
        # that is still Base's raising stub -- exactly the lie `formats`
        # exists to avoid. Overriding the method is the only way to claim
        # the capability. Item 04's conversion targets stay declared,
        # because a list of targets is data rather than a boolean.
        def capabilities
          OPERATIONS.reject { |_, method| instance_method(method).owner == Base }.keys
        end
      end

      # The image's own format, not the first one this handler declares --
      # a handler owning :svg and :svgz would otherwise name :svg however
      # it was reached. The operation named is the user-facing one, so
      # `inspection` reports `inspect` (D2 renamed the method because Ruby
      # owns `inspect`, but the command is still `inspect`).
      def inspection(image)
        raise UnsupportedFormat.new(image.format, :inspect)
      end

      def conformance_report(image)
        raise UnsupportedFormat.new(image.format, :conform)
      end

      def convert(image, to:)
        raise UnsupportedFormat.new(image.format, :convert, target: to)
      end

      def repair(image, profile: nil) # rubocop:disable Lint/UnusedMethodArgument
        raise UnsupportedFormat.new(image.format, :repair)
      end

      private

      # The one shape every handler needs and none of them differ on: a
      # parse that did not get far enough to report anything, carrying the
      # single error that says why. Severity is not a parameter because
      # there is only one answer -- an inspection that failed to parse has
      # nothing to warn about.
      #
      # The image's own format, for the same reason `inspection` names it:
      # a handler owning :svg and :svgz must not report :svg for both.
      #
      # `parse_status: "failed"` makes no validity claim; that belongs to
      # conform alone (D17).
      def failed_inspection(image, code:, message:)
        Models::Inspection.new(
          format: image.format.to_s,
          parse_status: "failed",
          issues: [Models::Issue.new(severity: "error", code: code, message: message)]
        )
      end
    end

    private_constant :Base
  end

  # Private where it is defined, so the guarantee survives this file
  # being required on its own rather than through the entry point.
  private_constant :Handlers
end
