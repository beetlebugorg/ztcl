- **`ztcl::json encode -schema` counts `optional` in its depth limit**: a schema with thousands of nested `optional` schemas crashed the host. It now gives the error `ZT JSON DEPTH` after 512 levels, as `list` and `object` do.
<!-- area: Modules -->
