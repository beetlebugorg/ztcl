<!-- area: Core -->
- **`switch -regexp -indexvar` counts characters** (#2599). It gave the offsets of the UTF-8 bytes, so each index after a character such as `é` was too large.
