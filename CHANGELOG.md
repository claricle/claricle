# Changelog

## Unreleased

- Binary CGM to PDF now draws TEXT and RESTRICTED TEXT with character
  height, colour, alignment and standard PDF fonts. Missing or unknown
  fonts fall back to Helvetica with a warning. The CLI accepts
  `claricle convert drawing.cgm --output drawing.pdf`. CGM to SVG and
  PNG require a PDF handler with the corresponding output engine.
