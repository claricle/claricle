# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Dictionary operator handlers (dict-specific only). Generic
        # collection operators (get / put / length / getinterval /
        # putinterval) live in the +Container+ module because they
        # dispatch on operand type at runtime.
        module Dictionary
          # The base PsVisitor class initializes +@dict_stack+ as a
          # single-element array (the global dictionary). Modules assume
          # it exists; they do not re-initialize.

          def visit_dict(_op, _ctx)
            @stack.pop if @stack.last.is_a?(Numeric)
            @stack << {}
          end

          def visit_begin(_op, _ctx)
            value = @stack.pop
            @dict_stack << (value.is_a?(Hash) ? value : {})
          end

          def visit_end(_op, _ctx)
            @dict_stack.pop if @dict_stack.length > 1
          end

          def visit_def(op, _ctx)
            # Plain findfont leaves its literal between the alias and the font.
            # Remove it only when the parsed def key identifies that stack shape.
            @stack.delete_at(-2) if @stack.last.is_a?(Font::FontRef) && @stack[-3].equal?(op.key)

            if runtime_definition?(op)
              key, value = @stack.pop(2)
              @dict_stack.last[normalize_key(key)] = value
            else
              @stack.pop(2) if @stack[-2].equal?(op.key)
              key = normalize_key(op.key)
              @dict_stack.last[key] = op.value
            end
          end

          def runtime_definition?(op)
            op.key.is_a?(Model::Computed) || @stack.last.is_a?(Font::FontRef) ||
              (op.value.is_a?(Model::Computed) && @stack[-2].equal?(op.key)) ||
              (encoding_assignment?(@stack[-2]) && Encodings::TABLES.key?(@stack.last))
          end
          private :runtime_definition?

          def visit_load(op, _ctx)
            key = normalize_key(op.key)
            @dict_stack.reverse_each do |dict|
              if dict.key?(key)
                @stack << dict[key]
                return
              end
            end
            raise UndefinedOperatorError, "no value bound to /#{key}"
          end

          def visit_store(op, _ctx)
            key = normalize_key(op.key)
            @dict_stack.reverse_each do |dict|
              if dict.key?(key)
                dict[key] = op.value
                return
              end
            end
            @dict_stack.last[key] = op.value
          end

          def visit_known(op, _ctx)
            key = normalize_key(op.key)
            dict = op.dict.is_a?(Hash) ? op.dict : {}
            @stack << dict.key?(key)
          end

          # These operators currently arrive as UnknownOperator nodes from
          # postscript; their operands are resolved on the runtime stack.
          def visit_where(_op, _ctx)
            key = normalize_key(pop_value)
            dictionary = @dict_stack.reverse.find { |dict| dict.key?(key) }
            dictionary ||= system_dictionary if system_dictionary.key?(key)
            @stack << dictionary if dictionary
            @stack << !dictionary.nil?
          end

          def visit_languagelevel(_op, _ctx)
            @stack << 2
          end

          def system_dictionary
            @system_dictionary ||= begin
              Model::Operators.load_all!
              # Rectangle visitors only record a loss. Advertising them to
              # "where" would prevent programs from using their path fallbacks.
              keywords = Model::Operators.keywords - %w[rectclip rectfill rectstroke]
              keywords.select! { |keyword| respond_to?("visit_#{keyword}") }
              (keywords + %w[where languagelevel]).to_h do |keyword|
                [keyword, Model::UnknownOperator.new(keyword: keyword)]
              end
            end
          end

          def visit_currentdict(_op, _ctx)
            @stack << @dict_stack.last
          end

          def visit_countdictstack(_op, _ctx)
            @stack << @dict_stack.length
          end

          def visit_dictstack(_op, _ctx)
            @stack << @dict_stack.dup
          end

          def visit_maxlength(op, _ctx)
            # PS dictionaries can grow dynamically; report current size.
            @stack << dict_size(op.operand)
          end

          def dict_size(operand)
            case operand
            when Hash then operand.length
            when Model::Literals::Dictionary then operand.entries.length
            else 0
            end
          end

          def dict_stack
            @dict_stack ||= [{}]
          end
          # normalize_key is provided by PsVisitor::Common.
        end
      end
    end
  end
end
