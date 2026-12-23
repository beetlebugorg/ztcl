<!-- area: Core -->
- **A bracket of `regexp` with many separate characters needs no read of the whole list for each character of the text** (#2599). The engine now has the list in order. A bracket of 20,000 characters above U+00FF on a text of 10,000 characters took 0.8 seconds in a debug build, for a few compute units.
