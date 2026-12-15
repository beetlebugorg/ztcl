<!-- area: Compatibility -->
- **zlib dictionaries:** `zlib stream`, `$strm put`, and `zlib push` take `-dictionary`. A compressed stream names the dictionary in its zlib header, and a decompress with no dictionary or another one fails with `need dictionary` and the error code `TCL ZLIB NEED_DICT ID`.
