- **POSIX zones with day-of-year rules:** a zone such as `EST5EDT,J60,J300` or `EST5EDT,59,299` works in `clock`: `Jn` counts from 1 and skips February 29, and `n` counts from 0 (#2383).
<!-- area: Compatibility -->
