- **Fix `ztcl::sysinfo sample -parts fs` with a network drive that is away.** On Linux, the sample waited for as long as the server gave no answer. It now waits 500 ms at most, and `missing` names the mount (#2680).
<!-- area: Fixes -->
