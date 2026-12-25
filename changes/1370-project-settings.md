- **The project key `exec_timeout`** sets the time limit of a pipeline of `exec`, in `ztcl run` and a program of `ztcl build` (#1370). A word of the key `exec_env` can now be `NAME=VALUE`, such as `exec_env {PATH HOME LANG=C}`: each user gets that value. `ztcl build` now applies the key `net`, and `ztcl run` now applies the limits of the threads in `limits`.
<!-- area: Tools -->
