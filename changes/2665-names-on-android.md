<!-- area: Platforms -->
- **Fix the name lookup of `socket` and `http` on Android** (#2665).
  Android has no `/etc/resolv.conf`, so the DNS client of ztcl had no
  server there. An app on Android asks `getaddrinfo` of bionic now, as
  on macOS and iOS, with the same timeout and limits.
