# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Arithmetic / math operator handlers. Each pops operands from
        # the RUNTIME stack (not the AST), computes the result, and
        # pushes it back. The AST operands are for parse-time stack
        # shape only; at runtime they may be +Computed+ sentinels
        # (from chained ops) and must be ignored.
        module Arithmetic
          MAX_PRODUCT = (1 << MAX_INTEGER_BITS) - 1

          def visit_add(_op, _ctx)
            b = pop_runtime_number
            a = pop_runtime_number
            @stack << bounded_integer_result(a + b, "add")
          end

          def visit_sub(_op, _ctx)
            b = pop_runtime_number
            a = pop_runtime_number
            @stack << bounded_integer_result(a - b, "sub")
          end

          def visit_mul(_op, _ctx)
            b = pop_runtime_number
            a = pop_runtime_number
            if a.is_a?(Integer) && b.is_a?(Integer) && oversized_product?(a, b)
              raise SizeLimitError, "mul exceeds #{MAX_INTEGER_BITS} bits"
            end

            @stack << (a * b)
          end

          def visit_div(_op, _ctx)
            divisor = pop_runtime_number
            a = pop_runtime_number
            raise RenderError, "division by zero" if divisor.zero?

            @stack << (a.to_f / divisor)
          end

          def visit_idiv(_op, _ctx)
            divisor = pop_finite_number.to_i
            a = pop_finite_number.to_i
            raise RenderError, "division by zero" if divisor.zero?

            @stack << (a / divisor)
          end

          def visit_mod(_op, _ctx)
            divisor = pop_finite_number.to_i
            a = pop_finite_number.to_i
            raise RenderError, "modulo by zero" if divisor.zero?

            @stack << (a % divisor)
          end

          def visit_neg(_op, _ctx)
            @stack << -pop_runtime_number
          end

          def visit_abs(_op, _ctx)
            @stack << pop_runtime_number.abs
          end

          def visit_ceiling(_op, _ctx)
            @stack << pop_finite_number.ceil
          end

          def visit_floor(_op, _ctx)
            @stack << pop_finite_number.floor
          end

          def visit_round(_op, _ctx)
            @stack << pop_finite_number.round
          end

          def visit_truncate(_op, _ctx)
            @stack << pop_finite_number.truncate
          end

          def visit_sqrt(_op, _ctx)
            operand = pop_runtime_number
            raise RenderError, "sqrt of negative" if operand.negative?

            @stack << Math.sqrt(operand.to_f)
          end

          def visit_atan(_op, _ctx)
            b = pop_runtime_number
            a = pop_runtime_number
            @stack << (Math.atan2(a.to_f, b.to_f) * (180.0 / Math::PI))
          end

          def visit_cos(_op, _ctx)
            @stack << Math.cos(pop_runtime_number.to_f * Math::PI / 180.0)
          end

          def visit_sin(_op, _ctx)
            @stack << Math.sin(pop_runtime_number.to_f * Math::PI / 180.0)
          end

          def visit_ln(_op, _ctx)
            @stack << Math.log(log_operand)
          end

          def visit_log(_op, _ctx)
            @stack << Math.log10(log_operand)
          end

          def visit_exp(_op, _ctx)
            b = pop_runtime_number
            a = pop_runtime_number
            result = a.to_f**b.to_f
            raise RenderError, "exp requires a real result" unless result.real?

            @stack << result
          end

          private

          def bounded_integer_result(result, operator)
            if result.is_a?(Integer) && result.abs.bit_length > MAX_INTEGER_BITS
              raise SizeLimitError, "#{operator} exceeds #{MAX_INTEGER_BITS} bits"
            end

            result
          end

          def oversized_product?(a, b)
            return false if a.zero? || b.zero?
            return false if a.abs.bit_length + b.abs.bit_length <= MAX_INTEGER_BITS

            # Check the exact boundary without allocating the product.
            a.abs > MAX_PRODUCT / b.abs
          end

          def log_operand
            value = pop_finite_number
            raise RenderError, "logarithm requires a positive number" unless value.positive?

            value
          end

          def pop_finite_number
            value = pop_runtime_number
            raise RenderError, "expected a finite real number" unless value.real? && value.finite?

            value
          end

          # Pop a value off the RUNTIME stack and resolve it to a
          # number. Names that resolve via the dict stack are followed.
          # Falls back to 0 for unknown values (mirroring parse-time
          # tolerance for +Computed+ sentinels).
          def pop_runtime_number
            numeric_value(@stack.pop)
          end
        end
      end
    end
  end
end
