# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Control flow operator handlers. Each pops operands from the
        # RUNTIME stack (not the AST), so chained execution behaves
        # correctly. Bodies are +Procedure+ values that +descend_into_procedure+
        # walks in the current visitor context.
        module ControlFlow
          # Trim individual loops while retaining the shared execution budget.
          LOOP_LIMIT = 10_000

          def visit_if(_op, _ctx)
            body = @stack.pop
            condition = @stack.pop
            return unless truthy?(condition)

            descend_into_procedure(body)
          end

          def visit_ifelse(_op, _ctx)
            else_body = @stack.pop
            if_body = @stack.pop
            condition = @stack.pop
            if truthy?(condition)
              descend_into_procedure(if_body)
            else
              descend_into_procedure(else_body)
            end
          end

          def visit_repeat(_op, _ctx)
            body = @stack.pop
            count = pop_runtime_number
            raise RenderError, "repeat: invalid count" unless count.finite?

            [count.to_i, LOOP_LIMIT].min.times do
              descend_into_procedure(body)
            end
          rescue Eikogram::Ps::ExitSignal
            nil
          end

          def visit_loop(_op, _ctx)
            body = @stack.pop
            LOOP_LIMIT.times { descend_into_procedure(body) }
          rescue Eikogram::Ps::ExitSignal
            nil
          end

          def visit_for(_op, _ctx)
            body = @stack.pop
            limit = pop_runtime_number.to_f
            increment = pop_runtime_number.to_f
            value = pop_runtime_number.to_f
            raise RenderError, "for: zero increment" if increment.zero?

            iteration = 0
            while increment.positive? ? value <= limit : value >= limit
              break if iteration >= LOOP_LIMIT

              @stack << value
              descend_into_procedure(body)
              value += increment
              iteration += 1
            end
          rescue Eikogram::Ps::ExitSignal
            nil
          end

          def visit_exit(_op, _ctx)
            raise Eikogram::Ps::ExitSignal
          end

          def visit_quit(_op, _ctx)
            raise Eikogram::Ps::QuitSignal
          end

          def visit_exec(_op, _ctx)
            operand = @stack.pop
            case operand
            when Model::Literals::Procedure
              descend_into_procedure(operand)
            else
              @stack << operand
            end
          end

          def visit_stopped(_op, _ctx)
            body = @stack.pop
            descend_into_procedure(body)
            @stack << false
          end

          def descend_into_procedure(procedure, name: nil)
            check_stack!
            return unless procedure.is_a?(Model::Literals::Procedure)

            execute_procedure(procedure, name)
          end

          private

          def execute_procedure(procedure, name)
            # Empty procedures still consume work in nested loops.
            @recursion_depth += 1
            consume_step!
            if @recursion_depth > MAX_RECURSION
              label = name ? "procedure #{name}" : "procedure"
              raise RecursionLimitError, "#{label} exceeded recursion limit #{MAX_RECURSION}"
            end

            execute_nodes(procedure.body)
          ensure
            @recursion_depth -= 1
          end
        end
      end
    end
  end
end
