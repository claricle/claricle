# frozen_string_literal: true

require "spec_helper"
require "open3"

module Claricle
  module Postsvg
    RSpec.describe "PostScript font encodings" do
      it "keeps the encoding tables lazy when loading the font visitor" do
        script = <<~RUBY
          require "claricle/postsvg"
          Claricle::Postsvg::Visitors::PsVisitor.const_get(:Font)
          puts Claricle::Postsvg.autoload?(:Encodings)
        RUBY
        output, error, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script)
        expect(status).to be_success, error
        expect(output.strip).to eq("claricle/postsvg/encodings")
      end

      def render(body)
        Claricle::Postsvg.to_svg_with_ledger("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 100 100\n#{body}\n")
      end

      def reencode(encoding)
        <<~PS
          /Times-Roman findfont dup length dict begin
            { 1 index /FID ne {def} {pop pop} ifelse } forall
            /Encoding #{encoding} def
          currentdict end /NewF exch definefont pop
        PS
      end

      it "decodes both octal and hex bytes after copying and re-encoding a font" do
        svg, ledger = render(<<~PS)
          #{reencode('ISOLatin1Encoding')}
          /NewF findfont 14 scalefont setfont
          1 2 moveto (caf\\351) show <636166E9> show
        PS
        expect(svg.scan(%r{<text [^>]*>(.*?)</text>}).flatten).to eq(%w[café café])
        expect(svg).to include('font-family="Times-Roman"')
        expect(ledger).to be_empty
      end

      it "keeps the base encoding when the new font name precedes findfont" do
        svg, ledger = render(<<~PS)
          /NewF /Times-Roman findfont dup length dict begin
            { 1 index /FID ne {def} {pop pop} ifelse } forall
            /Encoding ISOLatin1Encoding def
          currentdict end definefont pop
          /Times-Roman findfont 14 scalefont setfont 1 2 moveto <E9> show
          /NewF findfont 14 scalefont setfont 1 20 moveto <E9> show
        PS
        expect(svg.scan(%r{<text [^>]*font-family="([^"]+)"[^>]*>(.*?)</text>})).to eq(
          [["Times-Roman", "Ø"], ["Times-Roman", "é"]],
        )
        expect(ledger).to be_empty
      end

      it "decodes literal C3 A9 as two Latin-1 bytes even when they form valid UTF-8" do
        svg, ledger = render(<<~PS)
          #{reencode('ISOLatin1Encoding')}
          /NewF findfont 14 scalefont setfont 0 0 moveto (é) show
        PS
        expect(svg).to include(">Ã©</text>")
        expect(ledger).to be_empty
      end

      it "maps StandardEncoding quoteright and restores the saved encoding" do
        svg, ledger = render(<<~PS)
          #{reencode('ISOLatin1Encoding')}
          /NewF findfont 14 scalefont setfont 0 0 moveto
          gsave /Times-Roman findfont 14 scalefont setfont <27E9> show grestore
          <E9> show
        PS
        expect(svg.scan(%r{<text [^>]*>(.*?)</text>}).flatten).to eq(%w[’Ø é])
        expect(ledger).to be_empty
      end

      it "keeps the family and size of a plain font bound with def" do
        svg, ledger = render(<<~PS)
          /F1 /Times-Roman findfont 24 scalefont def F1 setfont
          0 0 moveto (Hello) show
        PS
        expect(svg).to include('font-family="Times-Roman"', 'font-size="24"')
        expect(ledger).to be_empty
      end

      it "uses WinAnsi through a font bound with def" do
        svg, ledger = render(<<~PS)
          #{reencode('WinAnsiEncoding')}
          /F /NewF findfont 10 scalefont def F setfont
          0 0 moveto <809293> show
        PS
        expect(svg).to include(">€’“</text>")
        expect(ledger).to be_empty
      end

      it "uses the PostScript Latin-1 minus and accent slots" do
        svg, = render(<<~PS)
          #{reencode('ISOLatin1Encoding')}
          /NewF findfont 10 scalefont setfont 0 0 moveto <2D9092> show
        PS
        expect(svg).to include(">−ı´</text>")
      end

      it "still reports unrelated unknown names" do
        _, ledger = render("ISOLatin1Encoding MysteryOperator")
        expect(ledger.entries.map(&:feature)).to eq(%w[ISOLatin1Encoding MysteryOperator])
      end

      it "replaces unmappable bytes and reports the encoding and byte" do
        svg, ledger = render("0 0 moveto <410042> show")
        expect(svg).to include(">A�B</text>")
        expect(ledger.entries).to contain_exactly(
          have_attributes(feature: "show", kind: :approximated, detail: /StandardEncoding.*0x00/),
        )
      end
    end
  end
end
