- **The key `env` of a project** (#1372): a project lists the names of the environment variables of the user that its program gets, in `ztcl run` and after `ztcl build`. The array `env` and each program of `exec` start from these variables alone, so a variable outside the list does not reach a child.
<!-- area: Tools -->
