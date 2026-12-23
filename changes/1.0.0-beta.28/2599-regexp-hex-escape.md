<!-- area: Core -->
- **`\x` in a regular expression reads at most two digits at level 9.1 too** (#2599): `{\x61c}` matches `ac`. It read each hex digit.
