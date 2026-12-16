- **Tier 2 runs `&`, `|`, and `^` inline** (#2452): the bit operators of integers in a hot loop are machine instructions on x86-64 and arm64, not calls.
<!-- area: JIT -->
