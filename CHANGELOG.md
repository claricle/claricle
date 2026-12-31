# Changelog

## 0.3.7

- `Claricle::Postsvg` carries the eikogram-postsvg 0.3.4 feature set: colour
  spaces, shadings and tiling patterns lowered to SVG paint servers (Device,
  Indexed, Separation, DeviceN, ICCBased/CIE), `setcolorspace`/`setcolor`
  interpretation, Coverage surface/corpus reports, DSC body-marker skipping
  and typed-operator dispatch fallback in the PS visitor, font-copy and
  gradient text fixes, and canonical EPS goldens.
- `Claricle::Emfsvg` carries the eikogram-emfsvg 0.1.8 feature set: coverage
  counters and optional per-render recorder, EMF<->SVG lossiness ledgers,
  XML-illegal character stripping in the SVG builder, the Ractor-safe split
  with per-conversion clip-path IDs, the canonical SVG serializer
  (`canonical:` option), and the GDI/EMF+ colour policy.
- PostScript inspection follows eikogram-ps 0.2.x: outer-document DSC
  headers, CR line endings, `%%+` continuations joined into the field value,
  one-argument `%%Pages` read as a count, and SyntaxError for out-of-range
  numeric operands; non-finite box declarations no longer mark the whole
  header unreadable.
- PDF inspection reports `Eikogram::Pdf::LexError` for an unterminated
  string in a compressed object stream.

## 0.3.6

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
