<!-- area: Batteries -->
- **Add the fonts of a book to its EPUB archive** (#1563). `ztcl::typeset epub` takes `-fonts`, a dict from a face to the bytes of a font file, and the style sheet of the archive uses them. The check `typeset` runs epubcheck on an archive with fonts and figures when the program is on the computer.
