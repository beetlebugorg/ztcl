# References for the deflate compressor

`src/deflate.zig`, the compressor of the `zlib` command (`src/zlib.zig`), follows zlib, so that `zlib deflate`, `zlib compress`, `zlib gzip`, `zlib stream`, and `zlib push` give the same bytes as Tcl with the zlib of the system.

## zlib

Jean-loup Gailly and Mark Adler, zlib 1.3.2, the copy in `compat/zlib/` of the Tcl source at tag `core-9-1-0`. https://zlib.net and https://github.com/madler/zlib

**License:** zlib license (permissive). The text is at the top of `zlib.h`.

**How ztcl uses it:** `src/deflate.zig` follows these functions in the structure of ztcl, with a comment at each part that names the file and the function. It is not a translation line by line.

- `deflate.c`: the table of levels (`configuration_table`), `fill_window`, `slide_hash`, `longest_match`, `deflate_stored`, `deflate_fast`, `deflate_slow`, `deflateSetDictionary`, and the flushes of `deflate`.
- `deflate.h`: the sizes of the window, the hash, and the symbol buffer, and `_tr_tally`.
- `trees.c`: the static tables of `tr_static_init`, the Huffman trees of `build_tree`, `gen_bitlen`, and `gen_codes`, the trees of bit lengths of `scan_tree`, `send_tree`, and `build_bl_tree`, and the choice of a stored, static, or dynamic block of `_tr_flush_block`.

The settings are those of Tcl: a window of 32 KiB and memLevel 9. The output of the `zlib` command of `tclsh` 8.6.16 and 9.1 with the zlib 1.3 of the system was the reference of the tests.
