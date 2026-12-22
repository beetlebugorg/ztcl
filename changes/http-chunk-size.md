- **`http` refuses a chunk size with a sign or with more than 15 digits.** A size of `-1` or `-2` in a chunked reply set the reader to another state, so a part of the framing went into the body or the body ended early.
<!-- area: Modules -->
