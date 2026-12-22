<!-- area: Core -->
- **`clock` and `timerate` give an error for a number out of range** (#2599). `clock add`, `clock scan`, `clock format`, the rules of a time zone, and `timerate` ended the host program on some large numbers. A time past the range now gives `integer value too large to represent`, and `timerate` takes the longest time.
