<!-- area: Docs -->
- **The one-time sort of `sort-inbox.tcl` ends again:** with the event loop on by default, the command of its page watched the folder forever. The page runs a one-time sort with `--deny event`, and the use-case tests give each example 300 s, so a script that waits forever fails the check.

- **jit-diff compares runs with no clock and no event loop:** a script that prints the times of `time`, such as `bench/listops.tcl`, gave a difference on each run.
