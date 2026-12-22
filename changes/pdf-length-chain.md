- **`ztcl::pdf open` limits a chain of stream lengths**: a file in which the `/Length` of each stream is the next stream crashed the host. After 8 lengths the reader looks for `endstream`.
<!-- area: Modules -->
