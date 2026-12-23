# frozen_string_literal: true

module Claricle
  module Postsvg
    module Translation
      # Accumulator of Model::Operator instances that the PsRenderer
      # builds. Thin wrapper around an array; provides a uniform emit
      # surface so handlers don't all need to know how the program is
      # stored.
      class RecordEmitter
        # The operand builders are GLOBAL READ-ONLY: one table, built at
        # require, shared with every Ractor. So a builder is an object rather
        # than a lambda -- a Proc cannot be shared between Ractors -- and each
        # is a frozen, stateless value.

        # One Number per operand the record already carries.
        class OperandValues
          def call(record)
            record.operand_values.map { |value| Model::Literals::Number.new(value) }
          end
        end

        # Nothing: the keyword is the whole statement.
        class NoOperands
          def call(_record)
            []
          end
        end

        # One Number per named attribute.
        class AttributeNumbers
          def initialize(*attributes)
            @attributes = attributes
            freeze
          end

          def call(record)
            @attributes.map do |attribute|
              Model::Literals::Number.new(record.public_send(attribute))
            end
          end
        end

        # findfont accepts strings as well as names; whitespace must not
        # split a family name into separate PostScript tokens.
        class FontName
          def call(record)
            if record.name.match?(/\s/)
              [Model::Literals::StringLiteral.new(record.name)]
            else
              [Model::Literals::Name.new(record.name, literal: true)]
            end
          end
        end

        class ShownText
          def call(record)
            [Model::Literals::StringLiteral.new(record.text)]
          end
        end

        # The concatenation matrix, as one array of Numbers.
        class MatrixElements
          def call(record)
            elements = record.matrix.map { |value| Model::Literals::Number.new(value) }
            [Model::Literals::ArrayLiteral.new(elements)]
          end
        end

        NUMBER_OPERANDS = OperandValues.new.freeze
        NO_OPERANDS = NoOperands.new.freeze

        OPERAND_BUILDERS = Ractor.make_shareable({
          Model::Operators::Color::Setgray => NUMBER_OPERANDS,
          Model::Operators::Color::Setrgbcolor => NUMBER_OPERANDS,
          Model::Operators::GraphicsState::Setlinewidth => NUMBER_OPERANDS,
          Model::Operators::Path::Moveto => NUMBER_OPERANDS,
          Model::Operators::Path::Rmoveto => AttributeNumbers.new(:dx, :dy).freeze,
          Model::Operators::Path::Lineto => NUMBER_OPERANDS,
          Model::Operators::Path::Rlineto => NUMBER_OPERANDS,
          Model::Operators::Path::Curveto => NUMBER_OPERANDS,
          Model::Operators::Path::Rcurveto => NUMBER_OPERANDS,
          Model::Operators::Path::Arc => NUMBER_OPERANDS,
          Model::Operators::Path::Arcn => NUMBER_OPERANDS,
          Model::Operators::Transformations::Translate => NUMBER_OPERANDS,
          Model::Operators::Transformations::Scale => NUMBER_OPERANDS,
          Model::Operators::Font::Findfont => FontName.new.freeze,
          Model::Operators::Font::Scalefont => AttributeNumbers.new(:size).freeze,
          Model::Operators::Font::Show => ShownText.new.freeze,
          Model::Operators::GraphicsState::Setlinecap => AttributeNumbers.new(:cap_code).freeze,
          Model::Operators::GraphicsState::Setlinejoin => AttributeNumbers.new(:join_code).freeze,
          Model::Operators::Transformations::Concat => MatrixElements.new.freeze
        })

        attr_reader :records

        def initialize
          @records = []
        end

        def emit(record)
          # Operators built by the svg -> ps handlers carry their
          # operands as attributes; the serializer writes keywords only
          # and expects the operands as separate literal statements
          # ahead of the keyword (the shape the PS parse path produces).
          # Splice them in so the record stream round-trips.
          @records.concat(OPERAND_BUILDERS.fetch(record.class, NO_OPERANDS).call(record))
          @records << record
          self
        end

        def emit_many(records)
          records.each { |r| emit(r) }
          self
        end

        def length
          @records.length
        end

        def to_a
          @records.dup
        end
      end
    end
  end
end
