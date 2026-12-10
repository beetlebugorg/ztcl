# The data of the PDF reader

`src/pdf/fontdata.zig` holds the font data that the reader needs to read the text of a PDF file: the Adobe Glyph List, StandardEncoding, and the widths and metrics of the 14 standard fonts. `tools/gen/pdf-fonts.tcl` makes it from the files below, downloaded on 2026-12-08. The inputs are not in the repository.

## The Core 14 AFM files of Adobe

The widths, the ascent, the descent, the cap height, and the bounding box of Courier, Helvetica, and Times in four styles each, of Symbol, and of ZapfDingbats. The files are the copies in Apache PDFBox, https://github.com/apache/pdfbox/tree/trunk/pdfbox/src/main/resources/org/apache/pdfbox/resources/afm, with their `MustRead.html`. `fontdata.zig` keeps only those numbers. That is a change of the files, and the file says so. **License:** the notice of `MustRead.html`, in [licenses/adobe-core14-afm.txt](../../licenses/adobe-core14-afm.txt) with the copyright lines of the files.

## The Adobe Glyph List

`glyphlist.txt` (version 2.0) and `zapfdingbats.txt` of https://github.com/adobe-type-tools/agl-aglfn: the Unicode of each glyph name. **License:** BSD-3-Clause, [licenses/adobe-glyph-list.txt](../../licenses/adobe-glyph-list.txt).

| File | SHA-256 |
|---|---|
| `glyphlist.txt` | `a3b2f61ced9f3644cc0d4ecde5c59df34ca286c689d9484a43a710a81c466789` |
| `zapfdingbats.txt` | `f6394e3cb8a447e84a1dad75d4baaf2aa7f45dc104faf369f4720e1a774ef2dc` |
| `MustRead.html` | `b226bfc00e1b8b8a80c7b3cfbbc322d13b4b0401f94cdeafdd93b2210ad802eb` |
| `Courier.afm` | `e72833dda79161e3aaf385adfeb59c61c89a4a3e184f27d21c178056eea30e17` |
| `Courier-Bold.afm` | `1e86f0a949e316c08df32adc2fc2e2a92ed9902ffd54e3516e5a66a32db856da` |
| `Courier-BoldOblique.afm` | `e1349f5f306b16338972eaf7f43d7913535cc075a15189b5f3efc841aee3d02e` |
| `Courier-Oblique.afm` | `9e3494b4abb127a6586c095a377924514dd6956973f8f3b0bd7d6d00fcc89ea6` |
| `Helvetica.afm` | `5654761eab868ccb3080122accf13b4fb79edf37af09e1c57a881c35c334ee03` |
| `Helvetica-Bold.afm` | `59ac93091bc7e76eb6baf60210526a4df88fe107dd5e13eb0ae70c9fc6d91fb9` |
| `Helvetica-BoldOblique.afm` | `1f848276efd76c0e5020ef98ccb459005f5a022f56cb8579e52c98e33ffab03b` |
| `Helvetica-Oblique.afm` | `8c00ac46ca5963df22d4fc1153ea1246c8778475820378640c8d54d4fd3a46fe` |
| `Symbol.afm` | `13eeef80def2f9a8d3a31a980731376823e8b48340ff3891ffc1cc0299c0b4fe` |
| `Times-Bold.afm` | `37efa084183acfb06f45ad73bd75f6dd09b20d1e498c66ce1b9aa72b00db4ac7` |
| `Times-BoldItalic.afm` | `1bf83cee5300d4de1ce90681a2a2d70fd1876c664e91c1c4c6b6b5b12873b6da` |
| `Times-Italic.afm` | `2f34d3bc49530532daa690aec165b68368162d4c27d24fbe6a3fb24aae49a74a` |
| `Times-Roman.afm` | `b6dbde33196ff61f051f8468fb81a0dece63997a80b7fba058e8295f49480026` |
| `ZapfDingbats.afm` | `d3e7b9f6366ab0df06acbb217c8586c5962ff2efbd4e1b5566c7eaf5b745dd41` |

## The specifications of the font programs

The outlines of glyphs of `display` (`src/pdf/glyph.zig`, `cff.zig`, `type1.zig`) follow these specifications, with no code of other readers:

- The OpenType specification of Microsoft, the tables `head`, `maxp`, `cmap`, `loca`, and `glyf`: https://learn.microsoft.com/typography/opentype/spec/
- Adobe Technical Note 5176, The Compact Font Format Specification, with its standard strings (appendix A) in `cff.zig`, and Technical Note 5177, The Type 2 Charstring Format.
- Adobe Type 1 Font Format (version 1.1), for eexec, the charstrings, flex, and seac.
- ISO 32000-2, 9.6 and 9.9, for the glyph of a code of each kind of font.
