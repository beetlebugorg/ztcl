- **`zlib deflate`, `zlib compress`, `zlib gzip`, `zlib stream`, and `zlib push` give the bytes of Tcl** (#2383). A new compressor follows zlib at each level 0 to 9, with the flushes of a stream and a preset dictionary. The gzip header has the OS byte and the XFL byte of zlib, and the keys `os`, `type`, and `crc` of `-header`.
<!-- area: Compatibility -->
