<!-- area: Compatibility -->
- **`zlib push` on a nonblocking channel:** a read with no data yet gives nothing and is not the end of the data, as in Tcl, in place of the error "zlib push does not read a channel with -blocking 0 yet". A background `fcopy` from a socket with `zlib push gunzip` now copies the data (zlib-8.3).
