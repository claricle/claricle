# frozen_string_literal: true

require "spec_helper"
require "open3"

RSpec.describe Claricle::Postsvg::Error do
  # Errors raised inside the postscript gem. The `Claricle::Postsvg::*` names must
  # stay the very same classes: a Claricle::Postsvg-owned class could never be an
  # ancestor of `Eikogram::Postscript::ParseError`, so `rescue Claricle::Postsvg::ParseError`
  # would stop matching what conversion actually raises.
  let(:postscript_errors) do
    {
      ParseError: Eikogram::Postscript::ParseError,
      LexError: Eikogram::Postscript::LexError,
      SyntaxError: Eikogram::Postscript::SyntaxError,
      RenderError: Eikogram::Postscript::RenderError,
      StackUnderflowError: Eikogram::Postscript::StackUnderflowError,
      UndefinedOperatorError: Eikogram::Postscript::UndefinedOperatorError,
      RecursionLimitError: Eikogram::Postscript::RecursionLimitError,
      SizeLimitError: Eikogram::Postscript::SizeLimitError,
      SerializeError: Eikogram::Postscript::SerializeError,
      ExitSignal: Eikogram::Postscript::ExitSignal,
      QuitSignal: Eikogram::Postscript::QuitSignal,
    }
  end

  let(:svg_side_errors) do
    %i[TranslationError UnsupportedElementError UnresolvedReferenceError]
      .map { |name| Claricle::Postsvg.const_get(name) }
  end

  let(:user_facing_errors) do
    postscript_errors.except(:ExitSignal, :QuitSignal).values + svg_side_errors
  end

  it "loads Claricle::Postsvg::Error as a StandardError descendant" do
    expect(described_class < StandardError).to be(true)
  end

  it "makes every user-facing error descend from Claricle::Postsvg::Error" do
    user_facing_errors.each do |error|
      expect(error < described_class).to be(true), "#{error} is not a #{described_class}"
    end
  end

  it "names the postscript-owned errors by their own classes" do
    postscript_errors.each do |name, owner|
      expect(Claricle::Postsvg.const_get(name)).to equal(owner)
    end
  end

  it "keeps the legacy aliases pointing at the errors they alias" do
    expect(Claricle::Postsvg::ConversionError).to equal(Claricle::Postsvg::RenderError)
    expect(Claricle::Postsvg::UnsupportedOperatorError).to equal(Claricle::Postsvg::UndefinedOperatorError)
  end

  it "raises Claricle::Postsvg::ParseError for unparseable PostScript" do
    expect { Claricle::Postsvg.to_svg("%%BoundingBox: 0 0 10 10\n{{{") }
      .to raise_error(Claricle::Postsvg::ParseError)
  end

  it "raises Claricle::Postsvg::TranslationError for an SVG document with no root" do
    expect { Claricle::Postsvg.to_ps("<!-- no root element -->") }
      .to raise_error(Claricle::Postsvg::TranslationError, "no root element in SVG")
  end

  it "catches a failure from either direction with a single rescue" do
    caught = [
      caught_by_base_error { Claricle::Postsvg.to_svg("%%BoundingBox: 0 0 10 10\n{{{") },
      caught_by_base_error { Claricle::Postsvg.to_ps("<!-- no root element -->") },
    ]

    expect(caught).to all(be_a(described_class))
    expect(caught.map(&:class)).to eq([Claricle::Postsvg::SyntaxError, Claricle::Postsvg::TranslationError])
  end

  # Runs +block+ and returns the exception a `rescue Claricle::Postsvg::Error`
  # clause sees, so the spec exercises the clause downstream code uses.
  def caught_by_base_error
    yield
    nil
  rescue Claricle::Postsvg::Error => e
    e
  end

  describe "in a fresh Ruby process" do
    let(:lib_dir) { File.expand_path("../../../lib", __dir__) }

    def run_ruby(script)
      Open3.capture2e(Gem.ruby, "-I", lib_dir, "-e", script)
    end

    it "rescues Claricle::Postsvg::Error after require 'claricle/postsvg'" do
      output, status = run_ruby(<<~RUBY)
        require "claricle/postsvg"
        begin
          Claricle::Postsvg.to_svg("%%BoundingBox: 0 0 10 10\\n{{{")
        rescue Claricle::Postsvg::Error
          puts "rescued"
        end
      RUBY

      expect(status.success?).to be(true)
      expect(output).to eq("rescued\n")
    end

    it "defines Claricle::Postsvg::Error after a standalone require" do
      output, status = run_ruby(<<~RUBY)
        require "claricle/postsvg/errors"
        print Claricle::Postsvg::Error < StandardError
      RUBY

      expect(status.success?).to be(true)
      expect(output).to eq("true")
    end
  end
end
