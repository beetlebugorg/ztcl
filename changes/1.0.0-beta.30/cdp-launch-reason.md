<!-- notes: no -->
- **Show why a browser ended at its start** (ztcl#1700). `ztcl::cdp launch` stops at once when the browser ends before it gives its port, with the error `ZTCL CDP LAUNCH` and the first line of the errors of the browser. Before, it waited for the full time.
