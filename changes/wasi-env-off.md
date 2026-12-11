- **No `env` from `--allow exec` in a build with no `exec`**: `exec` turns on `env` only in a build that has `exec`. The WASI build has no `exec`, so `--allow exec` there keeps the array `env` absent, as the default is.
<!-- area: Platforms -->
