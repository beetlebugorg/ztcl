<!-- area: Embedding -->
- **A child interpreter no longer gets "memory limit exceeded" too early now and then (#2695).** The parsed form of `$name` had 4 bytes that nothing wrote. They could keep half of an old address, and then a list that was gone still counted. A parsed variable also takes 32 bytes now, and not 48.
