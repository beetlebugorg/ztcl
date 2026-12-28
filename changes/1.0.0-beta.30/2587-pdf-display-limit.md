<!-- area: Modules -->
- **Fix `ztcl::pdf display`, which ran the fonts of a PDF past the compute limit** (#2587): a small PDF with a bad font could keep the command busy for longer than the limit of the script allows. The work costs one unit for 64 operators, and each font has a cap. The command now runs the program of a glyph once for each page, also when the page shows it many times.
