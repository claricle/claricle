# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Operators that operate on any collection (string, array,
        # dictionary). The visitor dispatches by +is_a?+ on the
        # operand at runtime.
        module Container
          class RuntimeArray < Array; end

          def visit_length(op, _ctx)
            return @stack << @stack.pop.dictionary.size if @stack.last.is_a?(Font::FontRef)

            operand = op.operand
            value =
              case operand
              when String then operand.length
              when Array then operand.length
              when Hash then operand.length
              when Model::Literals::StringLiteral then operand.value.length
              when Model::Literals::ArrayLiteral then operand.elements.length
              when Model::Literals::Dictionary then operand.entries.length
              when Model::Literals::HexLiteral then operand.value.length / 2
              else 0
              end
            @stack << value
          end

          def visit_get(_op, _ctx)
            key = @stack.pop
            operand = @stack.pop
            value =
              case operand
              when Hash, Model::Literals::Dictionary
                operand[normalize_key(key)]
              when Array, Model::Literals::ArrayLiteral
                array = operand.is_a?(Array) ? operand : operand.elements
                array[get_index(key, array.length)]
              when String, Model::Literals::StringLiteral
                string = string_value(operand)
                string.getbyte(get_index(key, string.bytesize))
              end
            @stack << value
          end

          def get_index(key, length)
            index = key.is_a?(Model::Literals::Number) ? key.value : key
            unless index.is_a?(Numeric) && index.real? && index.finite? && index >= 0 && index < length
              raise RenderError, "invalid get index"
            end

            index.to_i
          end
          private :get_index

          def visit_put(_op, _ctx)
            # PS put mutates in place. Our value objects are immutable.
            # Marked as a comment in the output so the gap is visible.
            @ledger.record(direction: :ps_to_svg, feature: "put",
                           kind: :dropped,
                           detail: "in-place mutation is not supported; the value is not stored")
            @builder.comment("put: in-place mutation not supported")
          end

          def visit_getinterval(op, _ctx)
            operand = case op.operand
                      when String, Array then op.operand
                      when Model::Literals::StringLiteral then op.operand.value
                      when Model::Literals::ArrayLiteral then op.operand.elements
                      end
            return @stack << "" unless operand

            unless op.start.between?(0, operand.length) && op.count.between?(0, operand.length - op.start)
              raise RenderError, "invalid getinterval bounds"
            end

            @stack << operand[op.start, op.count]
          end

          def visit_putinterval(_op, _ctx)
            @ledger.record(direction: :ps_to_svg, feature: "putinterval",
                           kind: :dropped,
                           detail: "in-place mutation is not supported; the substring is not stored")
            @builder.comment("putinterval: in-place mutation not supported")
          end

          def visit_forall(_op, _ctx)
            body = @stack.pop
            collection = @stack.pop
            return unless body.is_a?(Model::Literals::Procedure)

            if collection.is_a?(Font::FontRef) && font_copy_procedure?(body)
              # Expose the new name in /NewF /Base findfont ... definefont.
              @stack.pop if font_literal_on_stack?(collection.literal)
              # The modeled font dictionary has only these two entries, no FID.
              @dict_stack.last.update(collection.dictionary)
              return
            end

            case collection
            when Array
              collection.each do |item|
                @stack << item
                descend_into_procedure(body)
              end
            when Hash, Model::Literals::Dictionary
              collection.each do |key, value|
                @stack << value
                @stack << key
                descend_into_procedure(body)
              end
            when String
              collection.each_byte do |byte|
                @stack << byte
                descend_into_procedure(body)
              end
            end
          rescue Eikogram::Postscript::ExitSignal
            nil
          end

          def visit_new_array
            count = pop_number
            unless count.finite? && count.between?(0, (2**31) - 1)
              raise RenderError, "array: invalid size"
            end
            raise SizeLimitError, "array allocation limit exceeded" if count > @remaining_array_slots

            size = count.to_i
            @remaining_array_slots -= size
            @stack << RuntimeArray.new(size)
          end

          def visit_astore(op, _ctx)
            array = @stack.last
            if array.is_a?(Array)
              raise StackUnderflowError, "astore: not enough values" if @stack.size <= array.size

              @stack.pop
              values = @stack.pop(array.size)
              @stack << (array.frozen? ? values : array.replace(values))
            else
              @stack << (op.array.is_a?(Array) ? op.array : [])
            end
          end

          def visit_search(op, _ctx)
            haystack = string_value(op.target)
            needle = string_value(op.pattern)
            if haystack && needle && (idx = haystack.index(needle))
              post = haystack[(idx + needle.length)..]
              @stack << post
              @stack << needle
              @stack << haystack[0, idx]
              @stack << true
            else
              @stack << haystack
              @stack << false
            end
          end

          def visit_anchorsearch(op, _ctx)
            haystack = string_value(op.target)
            needle = string_value(op.pattern)
            if haystack && needle && haystack.start_with?(needle)
              @stack << haystack[needle.length..]
              @stack << needle
              @stack << true
            else
              @stack << haystack
              @stack << false
            end
          end

          def visit_token(op, _ctx)
            text = string_value(op.target)
            return @stack << false unless text

            # PS token splits on whitespace and parses the next token.
            if (match = text.match(/\A\s*(-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?)/))
              @stack << match[1].to_f
              @stack << text[match[0].length..]
              @stack << true
            else
              @stack << false
            end
          end

          def visit_string(_op, _ctx)
            count = pop_runtime_number
            raise RenderError, "invalid string length" unless count.finite? && count >= 0
            raise SizeLimitError, "string allocation limit exceeded" if count > @remaining_string_bytes

            # Popped strings can still be referenced by dictionaries.
            length = count.to_i
            @remaining_string_bytes -= length
            @stack << ("\0" * length)
          end

          def visit_cvs(op, _ctx)
            text =
              case op.value
              when Numeric then op.value.to_s
              when String then op.value
              when Model::Literals::StringLiteral then op.value.value
              when Model::Literals::Name then op.value.value
              else op.value.to_s
              end
            @stack << text
          end
          # normalize_key and string_value are provided by PsVisitor::Common.
        end
      end
    end
  end
end
