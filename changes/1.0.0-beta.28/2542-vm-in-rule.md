<!-- area: Modules -->
- **Fixed:** the lists `-allow` and `-deny` of a guest of `ztcl::vm` refuse a rule of `in:` (#2542). The list took it as a rule for connections out. The network policy of the interpreter still refused each address that it does not allow.
