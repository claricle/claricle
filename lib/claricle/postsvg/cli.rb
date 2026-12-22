# frozen_string_literal: true

require "json"
require "thor"

module Claricle
  module Postsvg
    # Command-line interface. Thor-based. Auto-detects conversion
    # direction by file extension in +batch+.
    class CLI < Thor
      package_name "postsvg"

      EXIT_SUCCESS = 0
      EXIT_INPUT_NOT_FOUND = 1
      EXIT_CONVERSION_ERROR = 2
      EXIT_STRICT_LOSS = 3

      REPORT_FORMATS = %w[json text].freeze

      # Printed in the long description of every conversion command, so that
      # --help explains every status a conversion can exit with. Thor rewraps a
      # long description as paragraphs, which would destroy a list of statuses.
      EXIT_STATUS_SENTENCE =
        "A conversion exits with status #{EXIT_SUCCESS} when it succeeds, " \
        "#{EXIT_INPUT_NOT_FOUND} when the input file is not found, " \
        "#{EXIT_CONVERSION_ERROR} when the conversion fails, and " \
        "#{EXIT_STRICT_LOSS} when the --strict option rejects a conversion " \
        "that recorded at least one loss.".freeze

      class_option :report,
                   type: :string,
                   enum: REPORT_FORMATS,
                   desc: "print the loss report of the conversion " \
                         "(#{REPORT_FORMATS.join(', ')}); both formats list " \
                         "every recorded loss"

      class_option :strict,
                   type: :boolean,
                   desc: "write no output and exit with status " \
                         "#{EXIT_STRICT_LOSS} when the conversion records a loss"

      desc "convert INPUT [OUTPUT]",
           "Convert PostScript/EPS file to SVG (legacy alias for to-svg)"
      long_desc <<~DESC
        Convert a PostScript (.ps) or Encapsulated PostScript (.eps) file to SVG.

        If OUTPUT is not specified, SVG is written to stdout.

        With --report, the loss report goes to stdout when OUTPUT is given
        and to stderr otherwise, so that piped conversion output never
        mixes with report lines.

        Examples:

          $ postsvg convert input.ps output.svg
          $ postsvg convert input.eps > output.svg
          $ postsvg convert --report text input.eps output.svg

        #{EXIT_STATUS_SENTENCE}
      DESC
      def convert(input_path, output_path = nil)
        handle_input(input_path, output_path, method(:read_ps_to_svg),
                     direction: "PS/EPS -> SVG")
      end

      desc "to-svg INPUT [OUTPUT]", "Convert PostScript/EPS to SVG"
      long_desc <<~DESC
        Alias for `convert`. Reads PS or EPS, writes SVG.

        #{EXIT_STATUS_SENTENCE}
      DESC
      def to_svg(input_path, output_path = nil)
        convert(input_path, output_path)
      end

      desc "to-ps INPUT [OUTPUT]", "Convert SVG to PostScript"
      long_desc <<~DESC
        Convert an SVG file to PostScript source. If OUTPUT is not specified,
        PS source is written to stdout.

        With --report, the loss report goes to stdout when OUTPUT is given
        and to stderr otherwise, so that piped conversion output never
        mixes with report lines.

        Examples:

          $ postsvg to-ps input.svg output.ps
          $ postsvg to-ps input.svg > output.ps

        #{EXIT_STATUS_SENTENCE}
      DESC
      def to_ps(input_path, output_path = nil)
        handle_input(input_path, output_path, method(:read_svg_to_ps),
                     direction: "SVG -> PS")
      end

      desc "to-eps INPUT [OUTPUT]", "Convert SVG to Encapsulated PostScript"
      long_desc <<~DESC
        Like to-ps but emits an EPSF-3.0 header and a single-page program
        suitable for embedding.

        #{EXIT_STATUS_SENTENCE}
      DESC
      def to_eps(input_path, output_path = nil)
        handle_input(input_path, output_path, method(:read_svg_to_eps),
                     direction: "SVG -> EPS")
      end

      desc "batch INPUT_DIR [OUTPUT_DIR]",
           "Convert all PS/EPS/SVG files in a directory"
      long_desc <<~DESC
        The direction follows the file extension: a file ending in .ps or .eps
        becomes a .svg file, and a file ending in .svg becomes a .ps file.

        Output goes to OUTPUT_DIR if given, otherwise to INPUT_DIR.

        With --report json, one JSON array is written to stdout with one
        object per converted file, each holding the file name, its entries
        and its summary. With --report text, every file name is followed by
        its loss lines.

        With --strict, no output is written for a file that recorded a loss.

        A batch run exits with status #{EXIT_SUCCESS} when every file converts,
        #{EXIT_INPUT_NOT_FOUND} when the input directory is not found, and
        #{EXIT_STRICT_LOSS} when --strict rejects at least one file.
      DESC
      def batch(input_dir, output_dir = nil)
        unless Dir.exist?(input_dir)
          say "Error: Input directory '#{input_dir}' not found", :red
          exit EXIT_INPUT_NOT_FOUND
        end

        Dir.mkdir(output_dir) if output_dir && !Dir.exist?(output_dir)

        files = Dir.glob(File.join(input_dir, "*.{ps,eps,svg}"), File::FNM_CASEFOLD)
        if files.empty?
          say "No PS, EPS, or SVG files found in #{input_dir}", :yellow
          return
        end

        say "Found #{files.size} file(s) to convert", :cyan
        reports = files.filter_map { |path| convert_in_batch(path, input_dir, output_dir) }
        print_batch_report(reports)
        exit_batch_strict(reports)
      end

      desc "version", "Show version"
      def version
        say "postsvg version #{Claricle::Postsvg::VERSION}"
      end

      private

      def handle_input(input_path, output_path, reader, direction:)
        unless File.exist?(input_path)
          say "Error: Input file '#{input_path}' not found", :red
          exit EXIT_INPUT_NOT_FOUND
        end

        output, ledger = reader.call(File.read(input_path))
        print_report(ledger, stream: report_stream(output_path))
        exit_strict(ledger, input_path)
        if output_path
          File.write(output_path, output)
          say "Converted #{input_path} -> #{output_path} (#{direction})", :green
        else
          puts output
        end
      rescue Claricle::Postsvg::Error => e
        say "Conversion error: #{e.message}", :red
        exit EXIT_CONVERSION_ERROR
      rescue StandardError => e
        say "Unexpected error: #{e.message}", :red
        say e.backtrace.join("\n"), :red if options[:verbose]
        exit EXIT_CONVERSION_ERROR
      end

      # The report shares stdout with the converted output only when that
      # output goes to a file.
      def report_stream(output_path)
        output_path ? $stdout : $stderr
      end

      def print_report(ledger, stream:)
        return unless options[:report]

        stream.puts(options[:report] == "json" ? JSON.generate(report_hash(ledger)) : ledger.to_text)
      end

      # The ledger's own shape, with the file name in front when the report
      # covers one file of a batch.
      def report_hash(ledger, file: nil)
        file ? { "file" => file }.merge(ledger.to_h) : ledger.to_h
      end

      def exit_strict(ledger, input_path)
        return unless options[:strict]
        return if ledger.empty?

        say "Strict mode: #{input_path} recorded " \
            "#{count(ledger.size, 'loss')}; no output written", :red
        warn ledger.to_text unless options[:report]
        exit EXIT_STRICT_LOSS
      end

      def count(total, noun)
        "#{total} #{total == 1 ? noun : "#{noun}s"}"
      end

      def read_ps_to_svg(content)
        Claricle::Postsvg.to_svg_with_ledger(content)
      end

      def read_svg_to_ps(content)
        Claricle::Postsvg.to_ps_with_ledger(content)
      end

      def read_svg_to_eps(content)
        Claricle::Postsvg.to_eps_with_ledger(content)
      end

      # Converts one file of a batch. Returns the file and its ledger, or
      # nil when the file could not be converted.
      def convert_in_batch(path, input_dir, output_dir)
        ext = File.extname(path).downcase
        basename = File.basename(path, ".*")
        out_ext =
          case ext
          when ".svg" then ".ps"
          else ".svg"
          end
        out_dir = output_dir || input_dir
        out_path = File.join(out_dir, "#{basename}#{out_ext}")

        output, ledger = batch_reader(ext).call(File.read(path))
        unless strict_loss?(ledger, path)
          File.write(out_path, output)
          say "  #{path} -> #{out_path}", :green
        end
        [path, ledger]
      rescue Claricle::Postsvg::Error => e
        say "  #{path}: #{e.message}", :red
        nil
      end

      def batch_reader(ext)
        return method(:read_svg_to_ps) if ext == ".svg"

        method(:read_ps_to_svg)
      end

      def strict_loss?(ledger, path)
        return false unless options[:strict]
        return false if ledger.empty?

        say "  #{path}: strict mode, #{count(ledger.size, 'loss')} recorded; " \
            "no output written", :red
        true
      end

      def print_batch_report(reports)
        return unless options[:report]

        if options[:report] == "json"
          objects = reports.map { |file, ledger| report_hash(ledger, file: file) }
          $stdout.puts JSON.generate(objects)
        else
          reports.each do |file, ledger|
            $stdout.puts "#{file}: #{count(ledger.size, 'loss')}"
            $stdout.puts ledger.to_text
          end
        end
      end

      def exit_batch_strict(reports)
        return unless options[:strict]

        lossy = reports.count { |_file, ledger| !ledger.empty? }
        return if lossy.zero?

        say "Strict mode: #{count(lossy, 'file')} of #{reports.size} converted " \
            "recorded #{count(lossy, 'loss')}", :red
        exit EXIT_STRICT_LOSS
      end
    end
  end
end
