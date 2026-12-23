<!-- area: Compatibility -->
- **`binary encode` and `binary decode` do not cut a character above U+00FF** (#2599): they used its low byte with no error. `binary encode uuencode` gives an error for a `-wrapchar` that a decoder reads as data.
