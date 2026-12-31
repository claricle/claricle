# frozen_string_literal: true

module Fuzz
  # Bounded documents with a local PRNG: neither generation nor replay depends
  # on RSpec's ordering seed or the process-wide random state.
  class SvgDocumentGenerator
    COLORS = %w[black red blue #12ab34 #abcdef].freeze
    PATH_ARITIES = { "M" => 2, "L" => 2, "H" => 1, "V" => 1,
                     "C" => 6, "S" => 4, "Q" => 4, "T" => 2 }.freeze

    def self.call(seed:, malformed: false)
      new(seed).call(malformed: malformed)
    end

    def initialize(seed)
      @seed = seed
      @random = Random.new(seed)
    end

    def call(malformed: false)
      shapes = elements.shuffle(random: @random).map { |name, attrs| element(name, attrs) }.join
      svg = <<~SVG.delete("\n")
        <svg xmlns="http://www.w3.org/2000/svg" width="300" height="300" viewBox="0 0 300 300">
        <g transform="#{transform}">#{shapes}</g></svg>
      SVG
      malformed ? corrupt(svg) : svg
    end

    private

    def number
      @random.rand(-200..200) / 4.0
    end

    def positive
      @random.rand(1..120) / 4.0
    end

    def coordinates(count)
      Array.new(count) { number }.join(" ")
    end

    def points
      Array.new(@random.rand(3..7)) { "#{number},#{number}" }.join(" ")
    end

    def elements
      [
        ["rect", { x: number, y: number, width: positive, height: positive }],
        ["circle", { cx: number, cy: number, r: positive }],
        ["ellipse", { cx: number, cy: number, rx: positive, ry: positive }],
        ["line", { x1: number, y1: number, x2: number, y2: number }],
        ["polyline", { points: points }],
        ["polygon", { points: points }],
        ["path", { d: path }],
      ]
    end

    def path
      [false, true].map do |relative|
        commands = PATH_ARITIES.map do |letter, count|
          "#{relative ? letter.downcase : letter} #{coordinates(count)}"
        end
        commands << "#{relative ? 'a' : 'A'} #{positive} #{positive} #{@random.rand(360)} " \
                    "#{@random.rand(2)} #{@random.rand(2)} #{coordinates(2)}"
        commands << (relative ? "z" : "Z")
        commands.join(" ")
      end.join(" ")
    end

    def element(name, attributes)
      attributes = attributes.merge(fill: COLORS.sample(random: @random),
                                    stroke: COLORS.sample(random: @random),
                                    "stroke-width" => positive)
      attrs = attributes.map { |key, value| %(#{key}="#{value}") }.join(" ")
      "<#{name} #{attrs}/>"
    end

    def transform
      "translate(#{coordinates(2)}) rotate(#{@random.rand(-180..180)}) " \
        "scale(#{positive / 10} #{positive / 10})"
    end

    def corrupt(svg)
      case @seed % 6
      when 0 then svg[0, @random.rand(1...svg.length)] # truncated XML
      when 1 then svg.sub("</g>", "</path>") # mismatched tag
      when 2 then svg.sub(/ d="[^"]*"/, ' d="M 0 0 C 1"') # incomplete path
      when 3 then svg.sub(/transform="[^"]*"/, 'transform="rotate(broken)"')
      when 4 then svg.sub(/points="[^"]*"/, 'points="1,2 invalid 3"')
      when 5 then svg.sub("<g ", '<g fill="&undefined;" ')
      end
    end
  end
end
