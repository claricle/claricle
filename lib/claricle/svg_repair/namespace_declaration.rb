# frozen_string_literal: true

module Claricle
  module SvgRepair
    # Adds a missing root SVG namespace declaration (or fills an empty one)
    # without touching an explicit non-SVG namespace. Only a root element
    # named svg, prefixed or not, is considered.
    module NamespaceDeclaration
      module_function

      def add_missing_namespace(text, fixes)
        found = RootScanner.root_tag(text)
        action = found && missing_namespace_action(found[:qname], found[:tag])
        return text unless action

        replace_root_namespace(text, found, action, fixes)
      end

      def replace_root_namespace(text, found, action, fixes)
        attribute, value, replace = action
        new_tag = rewrite_root_tag(found[:tag], attribute, value, replace)
        return text if new_tag == found[:tag]

        fixes << namespace_fix(attribute, value)
        text[0...found[:start]] + new_tag + text[(found[:finish] + 1)..]
      end

      def namespace_fix(attribute, value)
        Models::RepairFix.new(
          code: "svg.namespace_declaration_added",
          message: "Added SVG namespace declaration #{attribute}=\"#{value}\" to the root element",
          details: { "attribute" => attribute, "value" => value }
        )
      end

      def missing_namespace_action(qname, tag)
        prefix, local = qname.include?(":") ? qname.split(":", 2) : [nil, qname]
        return nil unless local == "svg"

        prefix ? prefixed_namespace_action(prefix, tag) : default_namespace_action(tag)
      end

      def prefixed_namespace_action(prefix, tag)
        attribute = "xmlns:#{prefix}"
        return nil if attribute_declared?(tag, attribute)

        [attribute, SVG_NAMESPACE, false]
      end

      def default_namespace_action(tag)
        return nil if tag.match?(/(?:\A|[\s<])xmlns\s*=\s*["'][^"']/)

        replace = tag.match?(/(?:\A|[\s<])xmlns\s*=\s*["']\s*["']/)
        ["xmlns", SVG_NAMESPACE, replace]
      end

      def attribute_declared?(tag, attribute)
        tag.match?(/(?:\A|[\s<])#{Regexp.escape(attribute)}\s*=/)
      end

      def rewrite_root_tag(tag, attribute, value, replace)
        declaration = %(#{attribute}="#{value}")
        return replace_empty_namespace(tag, declaration) if replace

        insertion = " #{declaration}"
        if tag.match?(%r{/\s*>\z})
          tag.sub(%r{/\s*>\z}) { |ending| insertion + ending }
        else
          tag.sub(/>\z/) { |ending| insertion + ending }
        end
      end

      def replace_empty_namespace(tag, declaration)
        tag.sub(/(?:\A|[\s<])xmlns\s*=\s*["']\s*["']/) do |match|
          prefix = match.start_with?("<") ? match[0] : " "
          "#{prefix}#{declaration}"
        end
      end

      private_class_method :replace_root_namespace, :namespace_fix, :missing_namespace_action,
                           :prefixed_namespace_action, :default_namespace_action,
                           :attribute_declared?, :rewrite_root_tag, :replace_empty_namespace
    end
  end
end
