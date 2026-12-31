# frozen_string_literal: true

# The native render ledger (eikogram/eikogram-emfsvg#36): the Rust EMF -> VIM -> SVG
# conversion and the Ruby lane must answer the same corpus drawings with the
# same output. Runs only where the eikogram-ffi cdylib is loadable (CI's
# native-runtime job, or a local `cargo build -p eikogram-ffi --release`);
# elsewhere it is skipped and the Ruby path is what the rest of the suite
# covers.
#
# Comparison is byte equality, with the emf88 gate's canonical quirk
# normalization as the recorded equivalence (the SVG model declares the
# renderer's tag-grammar whitespace non-representable; the same
# normalization is applied to both sides, quoted values never touched).
#
# Cohorts:
# * smoke — the parity corpus's smoke subset (deterministic across the
#   corpus's source groups, required to include EMF+ drawings).
# * corpus — every oracle-valid file of the pinned parity corpus
#   (EMF_FIXTURE_ROOT): each manifest fixture carries golden and round-trip
#   SVG oracles, and {Claricle::Emfsvg::SpecSupport::ParityCorpus#verify!} proves the
#   pinned revision and every digest before the lanes run. The corrupted
#   cohort is the corpus's error bucket — no SVG oracle, both lanes raise —
#   so it is excluded here like the etassia ledger's named error cases.
#
# The gate is the etassia lane shape: assert on :different only; a drawing
# the native engine refuses lands in the :unported bucket, is reported on
# the ledger line, and never gates (a missing engine is the designed
# fallback, never a silent switch). The ledger line warns, e.g.
# `native emfsvg: 208 same (14 raw, 194 quirk-normalized), 0 unported`.
require "spec_helper"
require_relative "../../../scripts/support/font_qualification"

RSpec.describe Claricle::Emfsvg::Runtime do
  let(:built_library) { saved_native_library || Claricle::Emfsvg::Native.library_path }
  let(:fonts) { FontQualification.for_corpus }
  let(:font_provider) { fonts.font_provider }
  let(:fixture_root) { ENV.fetch("EMF_FIXTURE_ROOT", nil) }

  # The smoke subset: deterministic across the corpus's source groups and
  # required to include EMF+ (emf-ea) drawings — the parity corpus's smoke
  # subset, never the whole corpus (the emf88 gate owns that).
  let(:subset) do
    root = fixture_root
    return [] if root.nil?

    { "emf" => 5, "emf-ea" => 5, "simple" => 4 }.flat_map do |group, take|
      directory = File.join(root, "spec/fixtures", group)
      Dir.glob(File.join(directory, "*.emf")).first(take)
    end
  end

  around do |example|
    with_fresh_runtime do
      with_native_library(built_library)
      next example.run unless built_library && fixture_root

      Dir.mktmpdir("emfsvg-native-fonts") do |directory|
        fonts.with_fontconfig(directory) do |env|
          @native_font_env = env
          example.run
        end
      end
    end
  end

  it "renders the smoke subset identically through Rust and Ruby" do
    skip "eikogram-ffi cdylib not built in this checkout" if built_library.nil?
    skip "corpus not configured (EMF_FIXTURE_ROOT unset)" if fixture_root.nil?

    expect(subset.size).to be >= 10
    expect(subset).to include(a_string_matching(%r{/emf-ea/}),
                              a_string_matching(%r{/emf/}),
                              a_string_matching(%r{/simple/}))

    same_raw = 0
    same_normalized = 0
    unported = []

    subset.each do |path|
      bytes = File.binread(path)
      with_runtime_mode("ruby")
      ruby_bytes = described_class.from_bytes(bytes, font_provider: font_provider).to_s.b

      with_runtime_mode("native")
      begin
        native_bytes = native_render(bytes)
      rescue Claricle::Emfsvg::Error, Claricle::Emfsvg::Native::NativeError => e
        unported << "#{path}: #{e.class}: #{e.message[0, 120]}"
        next
      end

      if native_bytes == ruby_bytes
        same_raw += 1
        same_normalized += 1
      elsif normalized(native_bytes) == normalized(ruby_bytes)
        same_normalized += 1
      else
        unported << "#{path}: first difference at byte #{first_difference(ruby_bytes, native_bytes)}"
      end
    end

    warn "native emfsvg render: #{same_normalized} same " \
         "(#{same_raw} raw, #{same_normalized - same_raw} quirk-normalized), " \
         "#{unported.size} unported"
    unported.each { |entry| warn "  unported #{entry}" }

    expect(unported).to eq([])
    expect(same_normalized).to eq(subset.size)
  end

  it "renders every oracle-valid corpus file identically through Rust and Ruby" do
    skip "eikogram-ffi cdylib not built in this checkout" if built_library.nil?
    skip "corpus not configured (EMF_FIXTURE_ROOT unset)" if fixture_root.nil?

    corpus = Claricle::Emfsvg::SpecSupport::ParityCorpus.new
    corpus.verify!
    sources = corpus.source_paths

    tally = { same: 0, raw: 0, different: [], unported: [] }

    sources.each do |path|
      bytes = File.binread(path)
      with_runtime_mode("ruby")
      ruby_bytes = described_class.from_bytes(bytes, font_provider: font_provider).to_s.b

      with_runtime_mode("native")
      begin
        native_bytes = native_render(bytes)
      rescue Claricle::Emfsvg::Error, Claricle::Emfsvg::Native::NativeError => e
        tally[:unported] << "#{File.basename(path)}: #{e.class}: #{e.message[0, 120]}"
        next
      end

      if native_bytes == ruby_bytes
        tally[:same] += 1
        tally[:raw] += 1
      elsif normalized(native_bytes) == normalized(ruby_bytes)
        tally[:same] += 1
      else
        tally[:different] << "#{File.basename(path)}: first difference at byte " \
                             "#{first_difference(ruby_bytes, native_bytes)}"
      end
    end

    warn "native emfsvg: #{tally[:same]} same " \
         "(#{tally[:raw]} raw, #{tally[:same] - tally[:raw]} quirk-normalized), " \
         "#{tally[:unported].size} unported"
    tally[:unported].each { |entry| warn "  unported #{entry}" }
    tally[:different].each { |entry| warn "  different #{entry}" }

    # The etassia ledger gate: fail on any :different. :unported is the
    # error/unknown bucket — reported, never a gate — and the ledger stays
    # collectively exhaustive: every oracle-valid file lands in exactly one
    # bucket.
    expect(tally[:different]).to eq([])
    expect(tally[:same] + tally[:unported].size).to eq(sources.size)
  end

  private

  # The pinned Rust v1 ABI accepts no render options and uses Fontconfig.
  # Restrict its lookup to the same four files as the Ruby provider.
  def native_render(bytes)
    previous = ENV.values_at("FONTCONFIG_FILE", "FONTCONFIG_PATH")
    ENV.update(@native_font_env)
    described_class.from_bytes(bytes).to_s.b
  ensure
    ENV["FONTCONFIG_FILE"], ENV["FONTCONFIG_PATH"] = previous
  end

  def normalized(svg)
    Claricle::Emfsvg::SpecSupport::QuirkNormalization.normalize(svg)
  end

  def first_difference(expected, actual)
    common = expected.bytes.zip(actual.bytes).take_while { |a, b| a == b }.count
    common.to_s
  end
end
