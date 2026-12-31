# frozen_string_literal: true

module Claricle
  module Postsvg
    module Visitors
      class PsVisitor
        # Color operator handlers. Each updates the current
        # GraphicsContext; the next paint operator reads the new colors.
        module Color
          # GLOBAL READ-ONLY: built here, deep-frozen, shared with every
          # Ractor.
          DEVICE_COLORS = Ractor.make_shareable(
            {
              "DeviceGray" => [:gray, 1],
              "DeviceRGB" => [:rgb, 3],
              "DeviceCMYK" => [:cmyk, 4],
            },
          )

          # Ledger detail for the profile-free CMYK to sRGB conversion
          # (docs/color-policy.adoc).
          CMYK_DETAIL = "converted to sRGB with the profile-free formula " \
                        "255 * (1 - c) * (1 - k); no color management"

          # Component counts of the CIE-based spaces, which have no sRGB
          # mapping yet but must still consume their setcolor operands.
          CIE_COMPONENTS = {
            "CalGray" => 1, "CIEBasedA" => 1,
            "CalRGB" => 3, "Lab" => 3, "CIEBasedABC" => 3, "CIEBasedDEF" => 3,
            "CIEBasedDEFG" => 4
          }.freeze

          # setcolorspace also sets the space's initial color (PLRM 4.8):
          # Indexed index 0, Separation/DeviceN tint 1.0, otherwise black.
          # A Separation/DeviceN loss is recorded here, once per space.
          def visit_setcolorspace(_op, _ctx)
            return drop_color_operator("setcolorspace") if @stack.empty?

            space = @stack.pop
            if (unknown = unknown_color_family(space))
              @ledger.record(direction: :ps_to_svg, feature: "setcolorspace", kind: :dropped,
                             detail: "unsupported color space #{unknown}: using black")
              return set_paint(Eikogram::Ps::Color::BLACK, color_space: space)
            end

            case color_family(space)
            when "Pattern" then @graphics.update(color_space: space)
            when "Indexed", "Separation", "DeviceN"
              initial = Array.new(component_count(space)) { color_family(space) == "Indexed" ? 0 : 1.0 }
              set_paint(space_color(space, initial, "setcolorspace"), color_space: space)
            else set_paint(Eikogram::Ps::Color::BLACK, color_space: space)
            end
          end

          def visit_setcolor(_op, _ctx)
            return drop_color_operator("setcolor") if @stack.empty?

            space = @graphics.current.color_space
            if color_family(space) == "Pattern"
              apply_pattern(@stack.pop, space)
            elsif unknown_color_family(space)
              # Discard one fallback operand (the index for an Indexed space).
              @stack.pop
            else
              components = pop_components(space)
              set_paint(space_color(space, components, "setcolor", record_tint: false))
            end
          end

          def visit_setgray(op, _ctx)
            color = Eikogram::Ps::Color.gray(op.gray.to_f)
            set_paint(color, color_space: "DeviceGray")
          end

          def visit_setrgbcolor(op, _ctx)
            color = Eikogram::Ps::Color.rgb(op.red.to_f, op.green.to_f,
                                                    op.blue.to_f)
            set_paint(color, color_space: "DeviceRGB")
          end

          def visit_setcmykcolor(op, _ctx)
            components = [op.cyan, op.magenta, op.yellow, op.key].map(&:to_f)
            color = device_color("DeviceCMYK", components)
            set_paint(color, color_space: "DeviceCMYK")
          end

          def visit_sethsbcolor(op, _ctx)
            color = hsb_to_color(op.hue.to_f, op.saturation.to_f,
                                 op.brightness.to_f)
            set_paint(color, color_space: "DeviceRGB")
          end

          private

          def drop_color_operator(feature, detail = "missing operand")
            @ledger.record(direction: :ps_to_svg, feature: feature,
                           kind: :dropped, detail: detail)
          end

          def set_paint(paint, **state)
            @graphics.update(fill_color: paint, stroke_color: paint, **state)
          end

          def color_array(value)
            case value
            when Model::Literals::ArrayLiteral then value.elements
            when Array then value
            end
          end

          def color_family(space)
            normalize_key(color_array(space)&.first || space)
          end

          # Check the base before running an Indexed lookup. Without a known
          # component count we cannot read a palette entry or validate a procedure.
          def unknown_color_family(space)
            family = color_family(space)
            family = color_family(color_array(space)&.at(1)) if family == "Indexed"
            return if DEVICE_COLORS.key?(family) || CIE_COMPONENTS.key?(family)
            return if %w[ICCBased Pattern Separation DeviceN].include?(family)

            family
          end

          def component_count(space)
            case color_family(space)
            when "Indexed", "Separation" then 1
            when "DeviceN" then color_array(color_array(space)&.at(1))&.length || 0
            when "ICCBased" then numeric_value(color_value(color_array(space)&.at(1), "N")).to_i
            when *CIE_COMPONENTS.keys then CIE_COMPONENTS.fetch(color_family(space))
            else DEVICE_COLORS.fetch(color_family(space), [nil, 0]).last
            end
          end

          def pop_components(space)
            @stack.pop(component_count(space)).map { |value| numeric_value(value) }
          end

          # record_tint: false skips duplicate alternate-space entries.
          # A newly failing transform still needs its own fallback entry.
          def space_color(space, components, feature, record_tint: true)
            family = color_family(space)
            case family
            when *DEVICE_COLORS.keys
              device_color(family, components)
            when "Indexed"
              indexed_color(color_array(space), components.first, feature, record_tint)
            when "Separation", "DeviceN"
              tint_color(color_array(space), components, feature, record_tint)
            else
              unsupported_paint(feature, "color space #{family}", "black")
            end
          end

          # Every CMYK paint, from setcmykcolor or setcolor, records the one
          # DeviceCMYK entry the color policy names.
          def device_color(family, components)
            method, arity = DEVICE_COLORS.fetch(family)
            record_color_loss("DeviceCMYK", CMYK_DETAIL) if family == "DeviceCMYK"
            values = Array.new(arity) { |index| components[index].to_f.clamp(0, 1) }
            Eikogram::Ps::Color.public_send(method, *values)
          end

          def indexed_color(space, index, feature, record_tint)
            _, base, limit, lookup = space
            index = index.to_i.clamp(0, [0, numeric_value(limit).to_i].max)
            count = component_count(base)
            values = indexed_components(lookup, index, count)
            if values&.length == count
              return space_color(base, values, feature, record_tint: record_tint)
            end

            unsupported_paint(feature, "Indexed lookup", "black")
          end

          def indexed_components(lookup, index, count)
            bytes = string_value(lookup)
            return procedure_components(lookup, [index], count) unless bytes

            entry = bytes.byteslice(index * count, count)
            entry&.bytes&.map { |byte| byte / 255.0 }
          end

          def tint_color(space, components, feature, record_tint)
            names = colorant_names(space)
            label = "#{color_family(space)} #{names.join(', ')}"
            unless valid_components?(components, names.size)
              return unsupported_tint(space, label, feature, record_tint)
            end

            if names.all?("None")
              record_color_loss(feature, "#{label}: no paint") if record_tint
              return nil
            end

            tints = components.map { |value| value.clamp(0, 1) }
            if names == ["All"]
              record_color_loss(feature, "#{label}: using inverse gray") if record_tint
              return Eikogram::Ps::Color.gray(1 - tints.first)
            end

            alternate_color(space, tints, label, feature, record_tint)
          end

          def alternate_color(space, tints, label, feature, record_tint)
            _, _, alternate, procedure = space
            values = procedure_components(procedure, tints, component_count(alternate))
            return unsupported_tint(space, label, feature, record_tint) unless values

            failure = @failed_tint_spaces&.delete(space)
            if record_tint || failure == :initial
              record_color_loss(feature, "#{label}: using alternate color space")
            end
            space_color(alternate, values, feature)
          end

          def unsupported_tint(space, label, feature, record_tint)
            @failed_tint_spaces ||= {}
            return Eikogram::Ps::Color::BLACK if !record_tint && @failed_tint_spaces[space]

            @failed_tint_spaces[space] = record_tint ? :initial : :subsequent
            @ledger.record(direction: :ps_to_svg, feature: feature, kind: :dropped,
                           detail: "unsupported tint transform for #{label}: using black")
            Eikogram::Ps::Color::BLACK
          end

          # Colorant names may be names or strings, e.g. /Spot or (Spot).
          def colorant_names(space)
            names = color_array(space)&.at(1)
            (color_array(names) || [names]).map { |name| string_value(name) || normalize_key(name) }
          end

          def procedure_components(procedure, inputs, count)
            return unless procedure.is_a?(Model::Literals::Procedure) && count.positive?

            result = run_color_procedure(procedure, inputs)
            result if valid_components?(result, count)
          rescue StandardError, Eikogram::Ps::ExitSignal, Eikogram::Ps::QuitSignal
            # A malformed procedure can also fail inside a Ruby numeric or
            # collection operation. Report only the enclosing color fallback.
            nil
          end

          # A missing operand invalidates the transform even when later
          # instructions leave the expected number of components.
          class ColorOperands < Array
            # dup reads the top operand without popping it.
            def last(*args)
              raise StackUnderflowError, "color procedure stack underflow" if args.empty? && empty?

              super
            end

            def pop(*args)
              raise StackUnderflowError, "color procedure stack underflow" if size < args.fetch(0, 1)

              super
            end
          end
          private_constant :ColorOperands

          # Keep the visitor's recursion depth and cumulative execution budgets.
          # Only the procedure's numeric results may escape into the drawing.
          def run_color_procedure(procedure, inputs)
            operands = @stack, @dict_stack, @ledger
            drawing = @builder, @graphics, @path, @saved_paths
            state = @failed_tint_spaces, @showpage_count, @defined_fonts
            @stack = ColorOperands.new(inputs)
            @dict_stack = @dict_stack.map(&:dup)
            @ledger = Ledger.new
            @builder = SvgBuilder.new
            @graphics = GraphicsStack.new
            @path = PathState.new
            @saved_paths = []
            @failed_tint_spaces = @showpage_count = @defined_fonts = nil
            descend_into_procedure(procedure)
            @stack if @ledger.empty?
          ensure
            @stack, @dict_stack, @ledger = operands
            @builder, @graphics, @path, @saved_paths = drawing
            @failed_tint_spaces, @showpage_count, @defined_fonts = state
          end

          def valid_components?(values, count)
            count.positive? && values&.length == count &&
              values.all? { |value| value.is_a?(Numeric) && value.real? && value.finite? }
          end

          def color_value(dictionary, key)
            case dictionary
            when Model::Literals::Dictionary, Hash then dictionary[key]
            end
          end

          def unsupported_paint(feature, label, fallback)
            record_color_loss(feature, "unsupported #{label}: using #{fallback}")
            fallback == "black" ? Eikogram::Ps::Color::BLACK : @graphics.current.fill_color
          end

          def record_color_loss(feature, detail)
            @ledger.record(direction: :ps_to_svg, feature: feature,
                           kind: :approximated, detail: detail)
          end

          # HSB to RGB. Standard algorithm.
          def hsb_to_color(h, s, v)
            raise RenderError, "non-finite HSB component" unless [h, s, v].all?(&:finite?)

            h = h % 1.0
            i = (h * 6).floor
            f = (h * 6) - i
            p = v * (1 - s)
            q = v * (1 - (f * s))
            t = v * (1 - ((1 - f) * s))
            r, g, b =
              case (i % 6)
              when 0 then [v, t, p]
              when 1 then [q, v, p]
              when 2 then [p, v, t]
              when 3 then [p, q, v]
              when 4 then [t, p, v]
              else        [v, p, q]
              end
            Eikogram::Ps::Color.rgb(r, g, b)
          end
        end
      end
    end
  end
end
