<!-- area: Core -->
- **`read` with a count ends at a character that the input cuts** (#2599): on a channel with `-blocking 0` and an encoding such as `unicode` or `shiftjis`, `read` ran until the memory limit when the last character had only its first bytes. It now gives the text before the character, and the next `read` continues with it.
