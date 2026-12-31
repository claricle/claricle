# Changelog

## Unreleased

- Depend on `eikogram-ps` (renamed from `eikogram-postscript`): the
  PostScript model namespace is now `Eikogram::Ps` and the require path is
  `eikogram/ps`.

## 0.3.5

- `conform` for SVG runs through the embedded eikogram-svg lens
  (`Eikogram::Svg.validate`); the standalone `eikogram-svg-conform` dependency
  is dropped and `validator_version` reports `Eikogram::Svg::VERSION`.
- `conform --profile` for PDF runs the named profiles through the embedded
  eikogram-pdf lens (`Eikogram::Pdf.validate`); issue codes follow the lens
  requirement ids (e.g. `pdf.6.1-2`).
- Binary CGM to PDF now draws TEXT and RESTRICTED TEXT with the requested
  capital height, colour, alignment and standard PDF fonts. Missing or unknown
  fonts fall back to Helvetica with a warning. The CLI accepts
  `claricle convert drawing.cgm --output drawing.pdf`.
- CGM to SVG and PNG now pass the rendered PDF to the registered PDF
  handler when it supports the requested target.
