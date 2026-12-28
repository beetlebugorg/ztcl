<!-- area: Compatibility -->
- **Fix the end of a program that writes to a closed pipe, in `exec` on macOS and in `ztcl::pty` on each system** (#2599). The program kept the setting of `ztcl` that ignores the signal of a closed pipe. So `exec yes | head -1` on macOS gave `yes: stdout: Broken pipe`, and now it gives `child killed: write on pipe with no readers`, as in tclsh.
