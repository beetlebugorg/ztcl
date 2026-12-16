- **The state of the current error in an interpreter is one group.** The fields `error_info`, `error_code`, `error_line`, `error_stack`, `in_error`, `err_data`, `err_data_msg`, and the other fields of the trace and the stack of an error are now the fields of `it.err`, such as `it.err.info`, `it.err.code`, `it.err.line`, `it.err.stack`, and `it.err.active` (#1638).
<!-- area: Core -->
