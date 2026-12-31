# frozen_string_literal: true

require "json"

module Claricle
  module Emfsvg
    # Conversion coverage: what a render did with each EMF record class.
    #
    # Coverage.call counts record occurrences across a corpus, including
    # no-op handlers, by wire class. The metafile header is separate from its
    # records and is not counted. The committed report lives at REPORT_PATH
    # and is refreshed with `rake coverage:report` over the pinned parity
    # corpus.
    module Coverage
      autoload :Recorder, "claricle/emfsvg/coverage/recorder"

      REPORT_PATH = "docs/coverage/emf_records.json"

      module_function

      def call(metafiles)
        counts = { "handled" => {}, "unhandled" => {} }
        metafiles.each do |metafile|
          metafile.each do |record|
            klass = RecordAccess.wire_class(record)
            group = Visitors::EmrVisitor::HANDLERS.key?(klass) ? "handled" : "unhandled"
            counts[group][klass.name] = counts[group].fetch(klass.name, 0) + 1
          end
        end
        counts.transform_values { |records| records.sort.to_h }
      end

      # The report for the EMF files at `paths`, as the bytes written to
      # REPORT_PATH. Files are parsed one at a time.
      def render_files(paths)
        render(call(paths.lazy.map { |path| Eikogram::Emf.parse(File.binread(path)) }))
      end

      def render(report)
        "#{JSON.pretty_generate(report)}\n"
      end
    end
  end
end
