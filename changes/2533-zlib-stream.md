- **A decompress stream and `zlib push` take time in line with the data.** A get decodes only the new blocks of the input, in place of all of it again.
<!-- area: Core -->
