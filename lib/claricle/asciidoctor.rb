# frozen_string_literal: true

require "claricle"

# Opt in with require "claricle/asciidoctor" after loading Asciidoctor.
# The extension publishes local EMF, PS, EPS and SVG images beside each
# source, in a directory per source filename and publish target, so
# receipts cannot overwrite one another:
#
#   <source dir>/claricle/<source basename>/<target>/receipt.json
#
# The HTML5 backend publishes `html` (SVG) and rewrites the image target
# to it; the PDF and DOCX backends publish `print` (EPS and PNG) and
# rewrite the image target to the PNG. Both set `claricle-receipt` and
# the legacy `vectory-receipt` attribute to the receipt path.
#
# The policy attribute is `claricle-conformance` (warn or error, default
# warn); the legacy `vectory-conformance` attribute is still accepted.
if defined?(Asciidoctor)
  require "asciidoctor/extensions"

  module Claricle
    module Asciidoctor
      class ConformanceError < Claricle::Error; end

      class Treeprocessor < ::Asciidoctor::Extensions::Treeprocessor
        include ::Asciidoctor::Logging

        BACKENDS = { "html5" => :html, "pdf" => :print, "docx" => :print }.freeze
        FORMATS = %w[.emf .ps .eps .svg].freeze
        POLICY_ATTRIBUTE = "claricle-conformance"
        LEGACY_POLICY_ATTRIBUTE = "vectory-conformance"

        def process(document)
          target = BACKENDS[document.backend]
          return document unless target

          policy = conformance_policy(document)

          document.find_by(context: :image, traverse_documents: true).each do |block|
            input = local_input(block)
            publish(block, input, target, policy) if input
          end
          document
        end

        private

        def conformance_policy(document)
          name = policy_attribute_name(document)
          value = document.attr(name, "warn")
          raise ArgumentError, "#{name} must be warn or error" unless %w[warn error].include?(value)

          value
        end

        def policy_attribute_name(document)
          return POLICY_ATTRIBUTE unless document.attr(POLICY_ATTRIBUTE, nil).nil?

          LEGACY_POLICY_ATTRIBUTE
        end

        def local_input(block)
          original = block.attr("target")
          return if ::Asciidoctor::Helpers.uriish?(original)
          return unless FORMATS.include?(File.extname(original).downcase)

          imagesdir = block.document.attr("imagesdir")
          return if imagesdir && ::Asciidoctor::Helpers.uriish?(imagesdir)

          input = block.normalize_system_path(original, imagesdir)
          input if File.file?(input)
        end

        def publish(block, input, target, policy)
          relative_dir = File.join("claricle", File.basename(input), target.to_s)
          out_dir = File.join(File.dirname(input), relative_dir)
          receipt = Claricle::Publish.call(input, out_dir: out_dir, targets: [target])
          receipt_path = File.join(out_dir, "receipt.json")
          block.set_attr("claricle-receipt", receipt_path)
          block.set_attr("vectory-receipt", receipt_path)
          check_conformance(receipt, policy, block.attr("target"))
          rewrite_target(block, receipt, target, relative_dir)
        end

        def rewrite_target(block, receipt, target, relative_dir)
          format = target == :html ? "svg" : "png"
          output = receipt.fetch("outputs").find { |file| file.fetch("format") == format }
          path = File.join(File.dirname(block.attr("target")), relative_dir, File.basename(output.fetch("path")))
          block.set_attr("target", path.delete_prefix("./"))
        end

        def check_conformance(receipt, policy, original)
          failed = receipt.fetch("outputs").select { |file| file.dig("conformance", "status") == "fail" }
          return if failed.empty?

          message = "Claricle conformance failed for #{original}: " \
                    "#{failed.map { |file| file.fetch("path") }.join(", ")}"
          raise ConformanceError, message if policy == "error"

          logger.warn(message)
        end
      end
    end
  end

  Asciidoctor::Extensions.register :claricle do
    treeprocessor Claricle::Asciidoctor::Treeprocessor
  end
end
