- **The project key `exec_env {PATH HOME}`** lists the variables of the user that a program of `exec` gets in a program of `ztcl build` and in `ztcl run`. A program gets no other variable, as with `--exec-env` of the `ztcl` program. With no key, it gets the array `env`, as before (#1372).
<!-- area: Tools -->
