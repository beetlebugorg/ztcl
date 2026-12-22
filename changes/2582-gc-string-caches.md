- **A collection frees the last long strings that a script measured** (#2582): the heap kept the address of each of the last 4 long strings for `string length`, `string index`, and the like, and the collector read those addresses as references, so up to 4 such strings stayed alive after each collection. The collector now forgets these caches first.
<!-- area: Core -->
