<!-- area: Compatibility -->
- **Fix the header that `zlib gunzip -headerVar` and `header` of a stream give** (#2599). `crc` is 1 only when the header has a checksum of its own, `type` is `text` when the header has it, a time of 0 is left out, and the header of a stream has no `size`.
