<!-- area: Compatibility -->
- **Fix two results of `encoding convertto utf-8` with a surrogate half in the text** (#2599, Tcl 9.1). `-profile replace` writes U+FFFD in its place, where it wrote the half itself. `-failindex` gives the text up to the half, where it gave an empty text.
