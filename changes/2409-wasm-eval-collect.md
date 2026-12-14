<!-- area: WebAssembly -->
`ztcl_eval` collects after an eval that grew the heap by 4 MiB, so the
WebAssembly memory stops growing when a host evaluates a big script
again and again.
