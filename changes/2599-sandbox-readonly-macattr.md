<!-- area: Core -->
- **A read-only folder on macOS keeps the attributes of its files** (#2599). `file attributes` with `-readonly`, `-creator`, `-type`, `-hidden`, or `-rsrclength` changed a file of a `--read-only` folder, and `-rsrclength 0` deleted its resource fork. Each one now gives `permission denied`.
