- **Files in the commands in Rust and Go** (#2379): with the capability `file`, a module of a project has the current folder of the program as its folder `/` of WASI, so `std::fs` and `os.ReadFile` read and write the files of the project. With no `file` it has no folder, as before.
<!-- area: Tools -->
