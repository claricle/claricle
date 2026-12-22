# frozen_string_literal: true

require "yaml"

# Ported from eikogram-postsvg's Rakefile: regenerates the pinned loss
# report for the conversion corpus (spec/fixtures/ledger/corpus.yml).
module LedgerCorpus
  ROOT = File.expand_path("../fixtures", __dir__)
  REPORT = File.join(ROOT, "ledger/corpus.yml")

  def self.generate
    require "claricle/postsvg"

    paths = Dir.glob("{ps2svg/**/*.{ps,eps},round_trip/**/*.svg}", base: ROOT)
    YAML.dump(paths.sort.to_h { |path| [path, convert(path)] })
  end

  def self.convert(path)
    source = File.read(File.join(ROOT, path))
    _, ledger = if path.end_with?(".svg")
                  Claricle::Postsvg.to_ps_with_ledger(source)
                else
                  Claricle::Postsvg.to_svg_with_ledger(source)
                end
    { "status" => "ok", "ledger" => ledger.to_h }
  rescue Claricle::Postsvg::Error => e
    { "status" => "error", "class" => e.class.name, "message" => e.message }
  end
  private_class_method :convert
end
