# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      # Walks a Model::Program and emits SVG via a SvgBuilder. Holds a
      # GraphicsStack (immutable snapshots), an operand stack (for
      # PostScript execution semantics that aren't expressed directly in
      # the operator node — e.g. user-defined procedures that call
      # arithmetic), and a current-path accumulator.
      #
      # Dispatch is per-category: a separate module mixed in for each
      # Model::Operators::* namespace. New operator categories = new
      # module + include line, not a switch edit.
      class PsVisitor
        MAX_RECURSION = 256
        MAX_OPERANDS = 65_536
        MAX_INTEGER_BITS = 4096
        MAX_STEPS = 1_000_000

        # Route these through the runtime stack even when the parser
        # supplies an UnknownOperator instead of a typed operator.
        RUNTIME_KEYWORDS = %w[setcolorspace setcolor makepattern setpattern shfill].freeze

        autoload :Stack, "claricle/postsvg/visitors/ps_visitor/stack"
        autoload :Arithmetic, "claricle/postsvg/visitors/ps_visitor/arithmetic"
        autoload :Boolean, "claricle/postsvg/visitors/ps_visitor/boolean"
        autoload :Path, "claricle/postsvg/visitors/ps_visitor/path"
        autoload :Painting, "claricle/postsvg/visitors/ps_visitor/painting"
        autoload :Color, "claricle/postsvg/visitors/ps_visitor/color"
        autoload :Shading, "claricle/postsvg/visitors/ps_visitor/shading"
        autoload :GraphicsState, "claricle/postsvg/visitors/ps_visitor/graphics_state"
        autoload :Transformations, "claricle/postsvg/visitors/ps_visitor/transformations"
        autoload :Dictionary, "claricle/postsvg/visitors/ps_visitor/dictionary"
        autoload :ControlFlow, "claricle/postsvg/visitors/ps_visitor/control_flow"
        autoload :Device, "claricle/postsvg/visitors/ps_visitor/device"
        autoload :Font, "claricle/postsvg/visitors/ps_visitor/font"
        autoload :Container, "claricle/postsvg/visitors/ps_visitor/container"
        autoload :Common, "claricle/postsvg/visitors/ps_visitor/common"

        attr_reader :graphics, :stack, :path, :builder, :ledger, :options

        # Optional per-render counters for Coverage.corpus_report. Unknown
        # routes are a subset of dispatches, including typed fallbacks.
        # @api private
        attr_writer :operator_counts, :unknown_counts

        def initialize(builder:, graphics: GraphicsStack.new, ledger: Ledger.new, options: Options.new)
          @builder = builder
          @graphics = graphics
          @ledger = ledger
          @options = options
          @stack = [] # operand stack for execution semantics
          @path = PathState.new
          @saved_paths = []
          @dict_stack = [{}] # runtime dict stack (mirrors PLRM dict stack)
          @recursion_depth = 0
          @remaining_steps = MAX_STEPS
          @remaining_string_bytes = Renderer::MAX_OUTPUT_BYTES
          # Budget eight bytes per array slot, including on narrower platforms.
          @remaining_array_slots = Renderer::MAX_OUTPUT_BYTES / 8
        end

        # Public entry: dispatch an operator node. Called from
        # Model::Operator#accept.
        def dispatch(method_name, operator, ctx)
          count_keyword(@operator_counts, operator)
          # A newer postscript release may register operators this visitor has
          # no handler for; those fall back to the unhandled-operator ledger entry.
          method_name = :visit_unknown unless self.class.public_method_defined?(method_name)
          public_send(method_name, operator, ctx)
        end

        # Visit a Program body.
        def visit_program(program)
          execute_nodes(program.body)
        rescue Eikogram::Ps::ExitSignal
          raise RenderError, "exit outside a loop"
        end

        def execute_nodes(nodes)
          nodes.each_with_index do |node, index|
            # A body DSC marker is a structural comment: it carries no painting
            # semantics and defines no #accept, so it is neither dispatched nor
            # charged against the recursion budget. The Serializer re-emits it.
            next if node.is_a?(Model::Program::DSCMarker)

            consume_step! if @recursion_depth.positive?
            if node.is_a?(Model::UnknownOperator) && (count = named_repeat_count(nodes, index))
              @stack << count
            else
              node.accept(self, nil)
            end
            check_stack!
          end
        end

        # The parser records a zero count for "name { ... } repeat".
        # Resolve the executable name while it is still present in the node stream.
        def named_repeat_count(nodes, index)
          return unless nodes[index + 1].is_a?(Model::Literals::Procedure)
          return unless nodes[index + 2].is_a?(Model::Operators::ControlFlow::Repeat)

          value = lookup_dict(nodes[index].keyword)
          numeric_value(value) if value.is_a?(Numeric) || value.is_a?(Model::Literals::Number)
        end

        def check_stack!
          raise SizeLimitError, "operand stack limit exceeded" if @stack.size > MAX_OPERANDS
        end

        def consume_step!(cost = 1)
          @remaining_steps -= cost
          raise SizeLimitError, "execution limit exceeded" if @remaining_steps.negative?
        end

        # Literal visits push themselves onto the operand stack.
        def visit_number(node, _ctx)
          @stack << node.value
        end

        def visit_name(node, _ctx)
          @stack << node
        end

        def visit_string_literal(node, _ctx)
          @stack << node.value
        end

        def visit_hex(node, _ctx)
          @stack << node
        end

        def visit_array(node, _ctx)
          @stack << node.elements
        end

        def visit_procedure(node, _ctx)
          @stack << node
        end

        def visit_dictionary(node, _ctx)
          @stack << node
        end

        # Default: unhandled operator becomes a comment. Keywords the parser
        # does not model yet but a visitor module handles (RUNTIME_KEYWORDS)
        # are routed to their visit_* method instead.
        def visit_unknown(operator, ctx)
          count_keyword(@unknown_counts, operator)
          if RUNTIME_KEYWORDS.include?(operator.keyword)
            return public_send(:"visit_#{operator.keyword}", operator, ctx)
          end
          return visit_where(operator, ctx) if operator.keyword == "where"
          return visit_languagelevel(operator, ctx) if operator.keyword == "languagelevel"
          return visit_new_array if operator.keyword == "array"
          return if handle_font_keyword(operator.keyword)

          # Name aliases and FontRefs are pushed as-is (numeric_value resolves
          # aliases when consumed); def'd procedures run.
          value = lookup_dict(operator.keyword)
          return execute_defined(value) unless value.nil?

          @ledger.record(direction: :ps_to_svg, feature: operator.keyword,
                         kind: :dropped, detail: "unhandled operator")
          @builder.comment("unhandled operator: #{operator.keyword}")
        end

        # A name bound with def: a procedure runs, any other value is
        # pushed (PLRM executable-name lookup).
        def execute_defined(value)
          case value
          when Model::Literals::Procedure then descend_into_procedure(value)
          when Model::Literals::Number then @stack << value.value
          else @stack << value
          end
        end

        # InvokeProcedure: descend into the body with the current state.
        def visit_invoke_procedure(invocation, _ctx)
          descend_into_procedure(invocation.procedure, name: invocation.name)
        end

        def count_keyword(counts, operator)
          counts[operator.keyword] += 1 if counts
        end

        private :execute_nodes, :named_repeat_count, :consume_step!, :check_stack!, :count_keyword

        # Helper for popping numbers off the operand stack.
        def pop_number
          v = @stack.pop
          numeric_value(v)
        end

        def pop_value
          @stack.pop || Model::Computed.new(operator_keyword: "(missing)")
        end

        # Path state: list of accumulated path commands and the current
        # pen position. Kept as a separate inner class so the visitor
        # body stays focused on dispatch + state mutations, not on path
        # geometry bookkeeping.
        class PathState
          attr_reader :commands, :current_x, :current_y
          attr_accessor :matrix

          def initialize
            @commands = []
            @current_x = 0.0
            @current_y = 0.0
            @subpath_start = nil
          end

          def empty?
            @commands.empty?
          end

          def initialize_copy(other)
            super
            @commands = other.commands.map(&:dup)
          end

          def move_to(x, y)
            @commands << "M #{fmt(x)} #{fmt(y)}"
            @current_x = x.to_f
            @current_y = y.to_f
            @subpath_start = [@current_x, @current_y]
          end

          def move_to_rel(dx, dy)
            @commands << "m #{fmt(dx)} #{fmt(dy)}"
            @current_x += dx.to_f
            @current_y += dy.to_f
            @subpath_start = [@current_x, @current_y]
          end

          def line_to(x, y)
            @commands << "L #{fmt(x)} #{fmt(y)}"
            @current_x = x.to_f
            @current_y = y.to_f
          end

          def line_to_rel(dx, dy)
            @commands << "l #{fmt(dx)} #{fmt(dy)}"
            @current_x += dx.to_f
            @current_y += dy.to_f
          end

          def curve_to(x1, y1, x2, y2, x3, y3)
            @commands << "C #{fmt(x1)} #{fmt(y1)} #{fmt(x2)} #{fmt(y2)} #{fmt(x3)} #{fmt(y3)}"
            @current_x = x3.to_f
            @current_y = y3.to_f
          end

          def curve_to_rel(dx1, dy1, dx2, dy2, dx3, dy3)
            @commands << "c #{fmt(dx1)} #{fmt(dy1)} #{fmt(dx2)} #{fmt(dy2)} #{fmt(dx3)} #{fmt(dy3)}"
            @current_x += dx3.to_f
            @current_y += dy3.to_f
          end

          def arc_to(rx, ry, x_axis_rotation, large_arc, sweep, x, y)
            @commands << "A #{fmt(rx)} #{fmt(ry)} #{fmt(x_axis_rotation)} " \
                         "#{large_arc ? 1 : 0} #{sweep ? 1 : 0} #{fmt(x)} #{fmt(y)}"
            @current_x = x.to_f
            @current_y = y.to_f
          end

          def append_deferred(command, x, y)
            @commands << command
            @current_x = x
            @current_y = y
          end

          # Keep constructed segments in their original frame, while expressing
          # the pen in the new user space for subsequent relative moves and text.
          def reframe(previous_matrix, matrix)
            mapping = coordinate_mapping(previous_matrix, matrix)
            @current_x, @current_y = mapping.apply_point(@current_x, @current_y).values_at(:x, :y)
            @commands.map! do |command|
              next command if command.is_a?(Proc)

              lambda do |paint_matrix|
                mapped_command(command, coordinate_mapping(previous_matrix, paint_matrix))
              end
            end
            @matrix = matrix unless empty?
            mapping
          end

          def coordinate_mapping(from, to)
            # Matrix#invert divides its coefficients; use floats even for a
            # literal integer matrix, so a scale of 2 has an inverse of 0.5.
            to.multiply(Matrix.new(a: 1.0, d: 1.0)).invert.multiply(from)
          end

          # Straight and cubic commands contain only coordinate pairs. Arcs
          # already carry deferred geometry and bypass this mapping in reframe.
          def mapped_command(command, mapping)
            return command if mapping.identity? || command == "Z"

            opcode, *coordinates = command.split
            offset_x, offset_y = opcode == opcode.downcase ? [mapping.e, mapping.f] : [0, 0]
            points = coordinates.map(&:to_f).each_slice(2).flat_map do |x, y|
              point = mapping.apply_point(x, y)
              [point[:x] - offset_x, point[:y] - offset_y]
            end
            "#{opcode} #{points.map { |value| fmt(value) }.join(' ')}"
          end

          def close
            @commands << "Z"
            @current_x, @current_y = @subpath_start if @subpath_start
          end

          def reset
            @matrix = nil
            @commands = []
            @current_x = 0.0
            @current_y = 0.0
            @subpath_start = nil
          end

          def to_path_d(paint_matrix = @matrix || Matrix.new)
            @commands.map do |command|
              command.is_a?(Proc) ? command.call(paint_matrix) : command
            end.join(" ")
          end

          def fmt(value)
            raise RenderError, "non-finite path coordinate" unless value.finite?

            FormatNumber.call(value)
          end
        end

        include Stack
        include Arithmetic
        include Boolean
        include Path
        include Painting
        include Color
        include Shading
        include GraphicsState
        include Transformations
        include Dictionary
        include ControlFlow
        include Device
        include Font
        include Container
        include Common
      end
    end
  end
end
