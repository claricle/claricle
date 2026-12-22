# frozen_string_literal: true

require "rexml/document"

# Reads what a converted document DRAWS, so a spec can assert the output still
# holds the source's shapes instead of only that bytes came out.
module ConvertSemantics
  FIXTURES = File.expand_path("../fixtures/convert", __dir__)

  Shape = Struct.new(:kind, :points, :color, :width)

  module_function

  def fixture_path(name, ext = "svg") = File.join(FIXTURES, "#{name}.#{ext}")

  def hex_to_rgb(paint)
    return [Regexp.last_match(1).to_i, Regexp.last_match(2).to_i, Regexp.last_match(3).to_i] if
      paint =~ /\Argb\((\d+),\s*(\d+),\s*(\d+)\)\z/

    paint.delete_prefix("#").scan(/../).map { |pair| pair.to_i(16) }
  end

  # What the SVG source asks to be drawn, in document order: SVG's own default
  # fill is black and its default stroke is none, and neither rect nor line
  # inside `defs` is rendered. Written from the SVG rules, not from any output.
  def expected_shapes(svg_path)
    root = REXML::Document.new(File.read(svg_path)).root
    shapes = []
    walk(root) { |element| shapes.concat(shapes_of(element)) }
    shapes
  end

  def walk(element, &block)
    return if element.name == "defs"

    yield element
    element.each_element { |child| walk(child, &block) }
  end

  def shapes_of(element)
    case element.name
    when "rect" then [rect_shape(element)]
    when "line" then line_shape(element)
    else []
    end
  end

  def rect_shape(element)
    x, y, w, h = %w[x y width height].map { |name| number(element.attributes[name]) }
    fill = element.attributes["fill"]
    Shape.new(:fill, [[x, y], [x + w, y + h]], fill ? hex_to_rgb(fill) : [0, 0, 0], nil)
  end

  def line_shape(element)
    stroke = element.attributes["stroke"]
    return [] unless stroke

    points = %w[x1 y1 x2 y2].map { |name| number(element.attributes[name]) }
    [Shape.new(:stroke, [points.first(2), points.last(2)], hex_to_rgb(stroke), 1)]
  end

  def number(text) = text.to_s.delete_suffix("px").to_f

  def painted_shapes(postscript) = Interpreter.new.run(postscript)

  # [min_x, min_y, max_x, max_y] of a path.
  def extent(points)
    xs = points.map(&:first)
    ys = points.map(&:last)
    [xs.min, ys.min, xs.max, ys.max]
  end

  # A small PostScript interpreter for the operators these writers emit:
  # path construction, colour, line width, gsave/grestore, fill and stroke.
  # Returns the painted shapes with ABSOLUTE points and colours scaled to
  # 0..255. Raises on an operator it does not know, so an unmodelled operator
  # is a failure here, never a silently skipped shape.
  #
  # postscript 0.2.2's serializer writes operands one per line, so the
  # interpreter carries an operand stack across lines rather than matching
  # one whole instruction per line.
  class Interpreter
    NUMBER = /\A-?\d+(?:\.\d+)?\z/
    IDENTITY = [[1, 0, 0], [0, 1, 0], [0, 0, 1]].freeze

    def initialize
      @state = { color: [0, 0, 0], width: 1, path: [], ctm: IDENTITY }
      @stack = []
      @operands = []
      @shapes = []
    end

    def run(postscript)
      postscript.each_line do |line|
        line = line.strip
        next if line.empty? || line.start_with?("%")

        tokenize(line).each { |token| apply(token) }
      end
      @shapes
    end

    private

    def tokenize(line)
      line.scan(/\[[^\]]*\]|\((?:\\.|[^\\)])*\)|\S+/)
    end

    def apply(token)
      case token
      when NUMBER then @operands << token.to_f
      when %r{\A[/\[(]} then @operands << token
      else apply_operator(token)
      end
    end

    def apply_operator(token)
      case token
      when "newpath", "gsave", "grestore", "fill", "stroke" then operator(token)
      when "closepath", "showpage" then nil
      when "setlinecap", "setlinejoin", "setfont", "show" then pop
      when "setrgbcolor" then colour
      when "setgray" then gray
      when "setlinewidth" then @state[:width] = pop
      else apply_geometry(token)
      end
    end

    def apply_geometry(token)
      case token
      when "moveto", "lineto", "rlineto" then step(token)
      when "translate" then translate
      when "scale" then scale
      when "concat" then concat_matrix
      when "findfont" then pop.then { @operands << :font }
      when "scalefont" then pop(2).then { |_size, _font| @operands << :font }
      else raise("ConvertSemantics: unmodelled PostScript token #{token.inspect}")
      end
    end

    def pop(count = 1)
      count == 1 ? @operands.pop : Array.new(count) { @operands.pop }
    end

    def colour
      b, g, r = pop(3)
      @state[:color] = [r, g, b].map { |channel| (channel * 255).round }
    end

    def gray
      level = pop
      @state[:color] = Array.new(3) { (level * 255).round }
    end

    def operator(name)
      case name
      when "newpath" then @state[:path] = []
      when "gsave" then @stack.push(@state.merge(path: @state[:path].dup))
      when "grestore" then @state = @stack.pop
      else paint(name.to_sym)
      end
    end

    # PLRM `translate` and `scale` compose onto the CTM.
    def translate
      ty, tx = pop(2)
      concat(1, 0, 0, 1, tx, ty)
    end

    def scale
      sy, sx = pop(2)
      concat(sx, 0, 0, sy, 0, 0)
    end

    def concat_matrix
      matrix = @operands.pop
      numbers = matrix.gsub(/[\[\]]/, "").split.map(&:to_f)
      raise "ConvertSemantics: malformed concat matrix #{matrix.inspect}" unless numbers.length == 6

      concat(*numbers)
    end

    # Cells are PostScript's [a b c d tx ty]; new CTM = given x current.
    def concat(*cells)
      given = [[cells[0], cells[2], cells[4]], [cells[1], cells[3], cells[5]], [0, 0, 1]]
      @state[:ctm] = @state[:ctm].map { |row| given.transpose.map { |column| dot(row, column) } }
    end

    def device(points)
      points.map { |x, y| @state[:ctm].first(2).map { |row| dot(row, [x, y, 1]) } }
    end

    def dot(left, right) = left.zip(right).sum { |one, other| one * other }

    def paint(kind)
      @shapes << Shape.new(kind, device(@state[:path]), @state[:color], kind == :stroke ? @state[:width] : nil)
    end

    def step(kind)
      y, x = pop(2)
      base = kind == "rlineto" ? @state[:path].last : [0, 0]
      @state[:path] << [x + base[0], y + base[1]]
    end
  end
end
