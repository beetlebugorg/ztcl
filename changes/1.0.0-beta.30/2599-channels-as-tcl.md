<!-- area: Compatibility -->
- **Fix 15 results of channels, encodings, and `zlib` that differed from Tcl** (#2599). `gets` keeps a blank line after a CR LF, and a CR LF in two parts is one line end. `fblocked`, `tell`, `seek`, and `chan truncate` after a read agree with Tcl. `chan copy` counts characters in 9.1 and writes the text before a bad byte. **A new socket writes CR LF, as in Tcl:** a program that needs LF sets `-translation lf` or `binary`. In 9.1 a strict channel refuses a character or a surrogate that it cannot write, and `zlib` refuses a character above U+00FF.
- **Fix a crash of `gets` on a UTF-16 channel** when a line end came in two parts.
- **Fix the build on an ARM computer whose processor lacks a part of its AES code.**
