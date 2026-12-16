- **The state of the traces in an interpreter is one group.** The fields `var_traces`, `exec_hooks`, `exec_strict`, `exec_quiet`, `exec_subst`, `hooked`, `trace_info`, `trace_shown`, `write_wiped`, `probes`, and `tape` of `Interp` are now the fields of `it.traces`, such as `it.traces.vars`, `it.traces.hooks`, and `it.traces.tape` (#1638).
<!-- area: Core -->
