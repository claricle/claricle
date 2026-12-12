# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in claricle.gemspec
gemspec

gem "rake"
gem "rspec"
gem "rubocop"
gem "rubocop-performance"
gem "rubocop-rake"
gem "rubocop-rspec"

# The conversion suite still models the PostScript that postscript 0.2.1 and
# postsvg 0.3.0 write. postscript 0.2.2 (2026-11-23) changed the emitted
# operators and the creator line, and postsvg 0.3.1 delegates to it, so 136
# examples -- spec/support/convert_semantics.rb's interpreter among them --
# read output they were not written against. Measured both ways on this
# branch, in the two most affected files: 223 examples, 1 failure pinned
# against 30 unpinned. Pinned here, in the development bundle only:
# claricle.gemspec keeps `postscript ~> 0.2.0` and `postsvg ~> 0.3.0`, and
# teaching the conversion specs and the interpreter the new writer is its own
# change.
gem "postscript", "= 0.2.1"
gem "postsvg", "= 0.3.0"
