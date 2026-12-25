# Changelog

## Unreleased

- Binary CGM to PDF now draws TEXT and RESTRICTED TEXT with the requested
  capital height, colour, alignment and standard PDF fonts. Missing or unknown
  fonts fall back to Helvetica with a warning. The CLI accepts
  `claricle convert drawing.cgm --output drawing.pdf`.
- CGM to SVG and PNG now pass the rendered PDF to the registered PDF
  handler when it supports the requested target.
