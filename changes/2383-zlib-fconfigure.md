<!-- area: Compatibility -->
- **zlib push:** `fconfigure` of a channel with a zlib transform lists `-checksum`, `-dictionary`, and `-header` after `-translation`, and a channel that writes gzip lists only `-checksum`, as Tcl does.
