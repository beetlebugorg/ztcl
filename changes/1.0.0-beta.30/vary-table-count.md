<!-- area: Fixes -->
- **A variable font whose instance has 4,096 tables or more is a bad font.** The directory of a font file states its search range in 16 bits, which holds the range of 4,095 tables at most. A build with the safety checks stopped with a panic on such a font, on each target.
