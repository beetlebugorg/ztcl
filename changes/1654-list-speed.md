- **`lreverse`, `lreplace`, and `linsert` are faster:** each builds its list in one block and writes each item one time. On a list of 200 items, `lreverse` takes 14% less time, `lreplace` 11%, and `linsert` 9% (#1654).
<!-- area: Core -->
