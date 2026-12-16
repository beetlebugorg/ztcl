- **The namespace tables of an interpreter are one group.** The fields `namespaces`, `ns_index`, `exports`, `ns_paths`, `ns_gone`, `ns_deletes`, and `object_ns_ending` of `Interp` are now the fields of `it.spaces`, such as `it.spaces.names`, `it.spaces.paths`, and `it.spaces.exports`. The current namespace stays `it.ns` (#1638).
<!-- area: Core -->
