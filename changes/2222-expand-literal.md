- **Parse a literal `{*}` word once.** A command keeps the items of a literal word with `{*}` for its next run: a loop of `list {*}{...}` with 52 items runs in 115 ms in place of 244 ms (ztcl#2222).
<!-- area: Core -->
