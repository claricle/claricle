# frozen_string_literal: true

require_relative "lib/claricle/version"

Gem::Specification.new do |spec|
  spec.name = "claricle"
  spec.version = Claricle::VERSION
  spec.authors = ["Ribose Inc."]
  spec.email = ["open.source@ribose.com"]

  spec.summary = "Detect, inspect, conform and convert image files in Ruby."
  spec.description = <<~HEREDOC
    Claricle detects an image's format from its bytes -- PNG, SVG, EMF, WMF,
    EPS, PS, PDF and CGM -- and gives one object and one set of models to
    work with. The name combines "clarity" and "particle". It inspects,
    checks conformance and converts between formats, wrapping eikogram-emf,
    eikogram-postscript, eikogram-svg, eikogram-pdf, eikogram-cgm,
    eikogram-svg-conform and eikopixel-png behind a single interface. The
    EMF <-> SVG, PostScript <-> SVG and CGM -> PDF converters are part of
    this gem.
  HEREDOC

  spec.homepage = "https://github.com/claricle/claricle"
  spec.license = "BSD-2-Clause"
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/claricle/claricle"
  spec.metadata["changelog_uri"] = "https://github.com/claricle/claricle/releases"
  spec.metadata["rubygems_mfa_required"] = "true"

  # Specify which files should be added to the gem when it is released.
  # The `git ls-files -z` loads the files in the RubyGem that have been added into git.
  spec.files = Dir.chdir(__dir__) do
    `git ls-files -z`.split("\x0").reject do |f|
      (f == __FILE__) || f.match(%r{\A(?:(?:bin|test|spec|features)/|\.(?:git|travis|circleci)|appveyor)})
    end
  end
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  spec.add_dependency "base64"
  spec.add_dependency "bigdecimal"
  spec.add_dependency "eikogram-cgm", "~> 0.1.1"
  spec.add_dependency "eikogram-emf", "~> 0.2", ">= 0.2.0"
  spec.add_dependency "eikogram-pdf", "~> 0.8.0"
  spec.add_dependency "eikogram-postscript", "~> 0.2.0"
  spec.add_dependency "eikogram-svg", "~> 0.14.0"
  spec.add_dependency "eikogram-svg-conform", "~> 0.2.2"
  spec.add_dependency "eikopixel-png", "~> 0.2.0"
  spec.add_dependency "fontisan", "~> 0.4.48"
  spec.add_dependency "leptris", "~> 1.10.1"
  spec.add_dependency "libpng", "~> 1.6"
  spec.add_dependency "lutaml", "~> 0.12.48"
  spec.add_dependency "parslet"
  spec.add_dependency "rexml", "~> 3.4.4"
  spec.add_dependency "thor", "~> 1.2"
end
