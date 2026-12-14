- **`ztcl::browser` and `ztcl::cdp` start a browser at a path with a space** (#2387): the `-chromium` option of `ztcl::browser configure` and the `-chrome` option of `ztcl::cdp::launch` are one path. Before, ztcl cut the path at the first space, so the usual path of Chrome on macOS failed.
<!-- area: Modules -->
