- **`zlib stream` and `zlib push` keep the dictionary of a decode that runs**: a `-dictionary` that a script gave in the middle of a decompression was used as the size of the first dictionary. A longer one stopped the host, and a shorter one gave wrong bytes.
<!-- area: Modules -->
