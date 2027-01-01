# Changelog

## 0.3.15

- The Ruby hub now exposes the eight raster codec formats (JPEG, WebP,
  TIFF, GIF, BMP, AVIF, JPEG XL, HEIC) through the native hub lane, with
  magic detection, hub-only handlers, the 17-format wire table in
  Claricle::Native, updated conversion matrix and real fixtures. Requires
  the native library from eikogram-svg 0.14.12+ (claricle-ffi 0.1.1+) for
  conversion; detection and registry wiring work with the gem alone.

## 0.3.14

- Vectory 0.13.7 parity: Claricle::Publish (EMF/PS/EPS/SVG inputs;
  html -> SVG, print -> EPS/PNG; Vectory receipt schema with conformance
  verdicts), claricle publish CLI, PNG render options on convert
  (--width/--height/--scale/--background/--font/--fallback-font/--font-manifest,
  -f/-o aliases), Claricle.image_resize / Claricle::ImageResize,
  claricle/asciidoctor extension (all four input formats, legacy attribute
  aliases), docs/migration-from-vectory.adoc and parity specs.

## 0.3.13

- Verifiable receipts on repair: Claricle.repair(receipt:, issued_at:,
  sign_key:) and claricle repair --receipt/--issued-at/--sign-key write a
  claricle.receipt v1 beside the repaired output (source/target svg, hashes
  and sizes, lossiness lossless, optional Ed25519 signature) through the
  same Writer preflight/atomic publish lifecycle as convert;
  claricle verify-receipt validates repair receipts.

## 0.3.12

- WMF handler: Claricle::Handlers::Wmf adds WMF inspection (placeable
  bounds, header metadata, record-type inventory, parse_status) backed by
  the eikogram-emf WMF parser, and converts WMF to the other formats
  through the native hub lane (WMF -> SVG/EMF/CGM/PDF/PS/PNG/DIB/QR) when
  the claricle-ffi native library is built from claricle 0.4.5 or later
  (eikogram-svg 0.14.10+); no WMF conform lens.

## 0.3.11

- Deterministic validation repair for agent-generated SVG:
  `Claricle.repair` / `Image#repair` and `claricle repair INPUT --output
  FILE [--profile] [--json] [--force]` apply safe, re-validated fixes
  (illegal XML characters, XML declaration position, missing root
  namespace, allowlisted SVG profile remediations) and report applied fixes
  and remaining issues (`Models::RepairResult`); non-SVG formats raise
  `UnsupportedFormat`. Conformance issues carry remediation hints
  (`Models::Issue#remediation`).

## 0.3.10

- Verifiable conversion receipts: `Claricle.convert(..., receipt:)` and
  `claricle convert --receipt FILE` write a deterministic
  `claricle.receipt` v1 JSON (source/target format, SHA-256 and byte size,
  lossiness and loss entries, optional caller-supplied `issued_at`, optional
  Ed25519 signature via OpenSSL). `Claricle::Receipt.verify` and
  `claricle verify-receipt` check hashes, format and signatures offline
  (exit 0 valid / 1 mismatch / 2 bad invocation).

## 0.3.9

- `conform` for EPS and PS through the embedded eikogram-ps lens: profiles
  `postscript-level-1` to `postscript-level-3` (level from `%%LanguageLevel`
  when no profile is named), diagnostics mapped to Claricle issues, DOS
  binary-preview EPS validated by its declared PostScript section.
- CGM in the hub: ISO/IEC 8632-4 clear-text CGM is detected as `:cgm`;
  `inspect` reports dimensions and metadata for binary and clear-text CGM;
  `conform` runs the WebCGM 2.1 lens (`webcgm.*` codes); clear-text CGM
  converts through its binary encoding.
- PDF inspect and conform bound decompression to 16 MiB per stream
  (`filter.max_decoded_bytes`): a stream that decodes past the cap is
  reported as `pdf.decompression_bound_exceeded` instead of allocating
  unbounded memory inside the 5 s deadline.

## 0.3.8

- `Claricle.detect` recognises DIB bytes (BITMAPCOREHEADER/BITMAPINFOHEADER
  V1-V5 and the OS/2 2.x 64-byte header), so the hub-only DIB format works
  from paths and bytes (`png` <-> `dib`, `dib` -> `qr`).
- EPS is reachable as a target from the hub lane: `cgm`/`pdf`/`qr` -> `eps`
  projects to PostScript through the hub and finishes through the Ruby
  PS -> EPS handler, making the advertised matrix symmetric wherever the hub
  has a `ps` target.
- The SVG structural scan classifies BOM-prefixed sources whose declared
  encoding cannot decode them as `svg.encoding_unusable` on every Ruby
  version (identical on 3.3-4.1) instead of depending on REXML's error class.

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
