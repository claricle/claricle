# frozen_string_literal: true

module RoundTrip
  # Reduces PostScript programs to the operator values that matter to a
  # round-trip comparison. Only operators are kept: every literal in the body
  # (numbers, names, strings, arrays, procedures, dictionaries) is an operand,
  # and the operator that consumes it carries its value through
  # ATTRIBUTE_READERS, so comparing operators compares the literals too. The
  # serializer's final showpage is a representation detail and is dropped.
  class Normalizer
    # Earlier eikogram-postscript 0.2 releases parsed these as unknown
    # operators. Resolve only the classes the installed parser registers.
    LEVEL_2_3_READERS = {
      "rectclip" => %i[operand_values],
      "rectfill" => %i[operand_values],
      "rectstroke" => %i[operand_values],
      "arct" => %i[x1 y1 x2 y2 radius],
      "setbbox" => %i[llx lly urx ury],
      "uappend" => %i[userpath],
      "upath" => %i[with_ucache],
      "ucache" => [],
      "clipsave" => [],
      "cliprestore" => [],
      "setstrokeadjust" => %i[enabled],
      "setoverprint" => %i[enabled],
      "setsmoothness" => %i[flatness],
      "gstate" => [],
      "setgstate" => %i[gstate],
      "currentgstate" => %i[gstate]
    }.freeze

    ATTRIBUTE_READERS = {
      Eikogram::Postscript::Model::Operators::Path::Moveto => %i[x y],
      Eikogram::Postscript::Model::Operators::Path::Rmoveto => %i[dx dy],
      Eikogram::Postscript::Model::Operators::Path::Lineto => %i[x y],
      Eikogram::Postscript::Model::Operators::Path::Rlineto => %i[dx dy],
      Eikogram::Postscript::Model::Operators::Path::Curveto => %i[x1 y1 x2 y2 x3 y3],
      Eikogram::Postscript::Model::Operators::Path::Rcurveto => %i[dx1 dy1 dx2 dy2 dx3 dy3],
      Eikogram::Postscript::Model::Operators::Path::Arc => %i[x y radius angle1 angle2],
      Eikogram::Postscript::Model::Operators::Path::Arcn => %i[x y radius angle1 angle2],
      Eikogram::Postscript::Model::Operators::Transformations::Translate => %i[tx ty],
      Eikogram::Postscript::Model::Operators::Transformations::Scale => %i[sx sy],
      Eikogram::Postscript::Model::Operators::Transformations::Rotate => %i[angle],
      Eikogram::Postscript::Model::Operators::Transformations::Concat => %i[matrix],
      Eikogram::Postscript::Model::Operators::Transformations::Setmatrix => %i[matrix],
      Eikogram::Postscript::Model::Operators::Font::Findfont => %i[name],
      Eikogram::Postscript::Model::Operators::Font::Scalefont => %i[font size],
      Eikogram::Postscript::Model::Operators::Font::Setfont => %i[font],
      Eikogram::Postscript::Model::Operators::Font::Show => %i[text],
      Eikogram::Postscript::Model::Operators::Font::Xyshow => %i[text dx dy],
      Eikogram::Postscript::Model::Operators::Font::Stringwidth => %i[text],
      Eikogram::Postscript::Model::Operators::Font::Charpath => %i[text stroke],
      Eikogram::Postscript::Model::Operators::GraphicsState::Setlinewidth => %i[width],
      Eikogram::Postscript::Model::Operators::GraphicsState::Setlinecap => %i[cap_code],
      Eikogram::Postscript::Model::Operators::GraphicsState::Setlinejoin => %i[join_code],
      Eikogram::Postscript::Model::Operators::GraphicsState::Setmiterlimit => %i[limit],
      Eikogram::Postscript::Model::Operators::GraphicsState::Setdash => %i[pattern offset],
      Eikogram::Postscript::Model::Operators::Color::Setgray => %i[gray],
      Eikogram::Postscript::Model::Operators::Color::Setrgbcolor => %i[red green blue],
      Eikogram::Postscript::Model::Operators::Color::Setcmykcolor => %i[cyan magenta yellow key],
      Eikogram::Postscript::Model::Operators::Color::Sethsbcolor => %i[hue saturation brightness],
    }.tap do |readers|
      registry = Eikogram::Postscript::Model::Operators
      registry.load_all!
      LEVEL_2_3_READERS.each do |keyword, fields|
        klass = registry[keyword]
        readers[klass] = fields if klass
      end
    end.freeze

    def self.call(program)
      new(program).call
    end

    def initialize(program)
      @program = program
    end

    def call
      records = @program.respond_to?(:body) ? @program.body : @program
      normalized = records.filter_map { |record| normalize_record(record) }
      normalized.pop if normalized.last&.first == "showpage"
      normalized
    end

    private

    def normalize_record(record)
      return unless record.is_a?(Eikogram::Postscript::Model::Operator)

      readers = ATTRIBUTE_READERS.fetch(record.class, [])
      attributes = readers.to_h do |reader|
        [reader, normalize_value(record.public_method(reader).call)]
      end
      [record.keyword, attributes]
    end

    def normalize_value(value)
      case value
      when Eikogram::Postscript::Model::Literals::Number,
           Eikogram::Postscript::Model::Literals::Name,
           Eikogram::Postscript::Model::Literals::StringLiteral
        normalize_value(value.value)
      when Eikogram::Postscript::Model::Literals::ArrayLiteral
        normalize_value(value.elements)
      when Eikogram::Postscript::Model::Computed
        :computed
      when Array
        value.map { |item| normalize_value(item) }
      when Float
        # Eikogram::Postscript::FormatNumber writes 4 decimals; rounding coarser than
        # that would turn 0.32549 vs a parsed 0.3255 into a false difference.
        value.round(4)
      else
        value
      end
    end
  end
end
