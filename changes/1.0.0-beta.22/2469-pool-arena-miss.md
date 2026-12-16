- **Find free pages for a new span faster.** After a collection, an arena of the page pool can have many free pages in short runs, and the pool scanned each such arena for each new span. An arena now keeps the shortest run that it did not find until the next free: with the faster resize, AWFY Havlak runs in 85 s in place of 109 s on x86 (ztcl#2469).
<!-- area: Core -->
