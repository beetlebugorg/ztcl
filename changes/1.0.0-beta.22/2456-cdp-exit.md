- **A browser of `ztcl::cdp` ends with ztcl (#2456).** When ztcl ends with no `ztcl::cdp close` (by `exit`, an uncaught error, `SIGTERM`, `SIGHUP`, or `SIGKILL`), the browser of `ztcl::cdp launch` and of `ztcl::browser` now ends, and its profile folder goes, on Linux and macOS. A small shell watches ztcl through a pipe that the OS closes when ztcl ends.
<!-- area: Core -->
