- **A check compares a script under `ztcl run` and as a built program** (#2392): the new check build-same of `./dev check` runs one project with `ztcl run` and as the program of `ztcl build`, and compares argv0, argv, argc, info script, a proc of a file of the project, info nameofexecutable, and the exit code.
<!-- area: Tools -->
