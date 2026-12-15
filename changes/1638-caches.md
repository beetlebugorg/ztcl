- **The caches in an interpreter are one group.** The fields `script_cache`, `expr_cache`, `lambda_cache`, `text_cache`, `list_cache`, `subst_cache`, and `regex_cache` of `Interp` are now the fields of `it.caches`, such as `it.caches.script` and `it.caches.regex` (#1638).
<!-- area: Core -->
