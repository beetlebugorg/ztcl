- **The Chrome of ztcl::cdp ends with ztcl:** a browser of `ztcl::cdp launch` or `ztcl::browser` runs under a small watcher, which ends it and deletes its profile folder when ztcl ends in any way: `exit` with no `ztcl::cdp close`, an uncaught error, SIGTERM, SIGHUP, or SIGKILL. Chrome also keeps its own temp folder in the profile folder (#2456).
<!-- area: Modules -->
