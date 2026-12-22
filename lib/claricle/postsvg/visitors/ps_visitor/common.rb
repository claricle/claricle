# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Helpers shared across multiple visitor modules. Mixed into
        # PsVisitor so every module sees the same helpers without
        # re-defining them. DRY: previously +normalize_key+ existed
        # in both Dictionary and Container.
        module Common
          # The parser substitutes zero when a procedure has no static
          # operands. Prefer the invocation's numeric stack values in that case.
          def drawing_operands(*literal)
            runtime = @stack.last(literal.size)
            if runtime == literal ||
                (@recursion_depth.positive? && literal.all?(&:zero?) &&
                 runtime.size == literal.size && runtime.all?(Numeric))
              return @stack.pop(literal.size)
            end

            literal
          end

          # Convert a key from any literal-typed value to the canonical
          # string form used in dictionary lookups.
          def normalize_key(key)
            case key
            when Model::Literals::Name then key.value
            when String then key.to_s.delete_prefix("/")
            else key.to_s
            end
          end

          # Coerce a runtime value to its underlying string content
          # (handles StringLiteral / HexLiteral / plain String).
          def string_value(node)
            case node
            when String then node
            when Model::Literals::StringLiteral then node.value
            when Model::Literals::HexLiteral then node.bytes
            end
          end

          # Resolve a value to a number, looking up names in the dict
          # stack when possible. A value that stays unknown is
          # approximated by 0 and recorded in the ledger.
          def numeric_value(value)
            seen = {}
            while value.is_a?(Model::Literals::Name)
              name = value.value
              raise RecursionLimitError, "cyclic numeric name: #{name}" if seen.key?(name)

              seen[name] = true
              entry = lookup_dict(name)
              return unknown_number(value) unless entry

              value = entry
            end

            case value
            when Numeric then value
            when Model::Literals::Number then value.value
            else unknown_number(value)
            end
          end

          def unknown_number(value)
            origin = value.is_a?(Model::Computed) ? "computed by #{value.operator_keyword}" : "not statically known"
            @ledger.record(direction: :ps_to_svg, feature: "operand",
                           kind: :approximated,
                           detail: "operand #{origin}; using 0")
            0
          end

          def lookup_dict(name)
            @dict_stack.reverse_each do |dict|
              return dict[name] if dict.key?(name)
            end
            nil
          end

          # PS truthiness: false, nil, and 0 are falsy. Everything else
          # (including the integer 1 and any non-zero Numeric, plus any
          # object) is truthy.
          def truthy?(value)
            return false if [false, nil].include?(value)

            return value != 0 if value.is_a?(Numeric)

            true
          end
        end
      end
    end
  end
end
