# Renderer

P8.1's font stack and P8.2's atlas pages build on `ResolvedFace` and
`FontMetrics`. P8.3 draws every character through shaped font glyphs.

## Font resolution

`FontCatalog` measures a primary monospaced face and resolves each grapheme
cluster in a fixed order:

1. emoji presentation (including ZWJ sequences);
2. the primary face;
3. user fallback families, in the order supplied;
4. CoreText's system cascade;
5. `LastResort`, reported as `.lastResort` instead of hidden.

Bold and italic use a real face when one exists. If the chosen face has no such
style, `ResolvedFace.syntheticBold` / `.syntheticItalic` ask the draw layer to
stroke or shear it, so synthesis is always the last resort.

Cluster lookups are memoised in a bounded least-recently-used cache. The cache
is per `FontCatalog`, which is not thread-safe; create one per renderer thread.

`FontMetrics` rounds the measured cell once at 1x and multiplies the integer
size for higher scales. A 2x cell is therefore exactly twice the 1x cell.

## Shaping

`FontCatalog.shape` groups adjacent clusters by resolved face, then asks
CoreText to shape each run. Shaping whole runs (rather than individual
clusters) is what produces Arabic joining forms and keeps combining marks
attached to their base.

## Tests

```sh
macos/Sources/Renderer/run-tests.sh
UPDATE_GOLDENS=1 macos/Sources/Renderer/run-tests.sh
```

The goldens under `Goldens/` are deterministic JSON at 1x and 2x. They cover
CJK, emoji ZWJ, combining marks, Arabic-shaped runs, Nerd Font symbols and box
art. Rewrite them only after reviewing the diff; they are the contract P8.2 and
P8.3 compare against.

`Goldens/glyph-weight-{metal,native}-{dark,light}-2x.png` are the evidence for
the Metal glyph-weight check: the same 12 pt line rendered through the Metal
path and through native CoreText on the dark and light paper. Regenerate them
with `UPDATE_GOLDENS=1 macos/Sources/TerminalView/run-tests.sh`; the same run
asserts the edge-pixel and ink histograms stay within 10% and 5% of native.
