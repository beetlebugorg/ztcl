- **A collection starts at 4 MiB of heap, not 16 MiB** (#1654). A script with little live data reuses blocks that are still in the cache, so `lreverse`, `lreplace`, and `linsert` of a list of 200 items take about half the time, and the string, list, dict, and recursion benchmarks of `bench/gc` run as fast or faster, with a heap of 4 MB in place of 16 MB.
<!-- area: Core -->
