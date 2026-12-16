<!-- area: Compatibility -->
- **zlib push:** after the end of a stream, `chan pop` gives back the bytes that follow the stream, and a new transform reads the bytes the channel had read, so a second `zlib push` decodes the next stream of a file, as in Tcl.
