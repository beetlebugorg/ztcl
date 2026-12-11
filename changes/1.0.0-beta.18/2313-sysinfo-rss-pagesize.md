- **`ztcl::sysinfo` rss on 16 KB pages** (#2313) The `rss` of a process uses the page size of the kernel, not 4096. On a kernel with 16 KB pages, such as the one of the Raspberry Pi 5, the value was 4 times too low.
<!-- area: Modules -->
