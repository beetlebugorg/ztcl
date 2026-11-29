# The command reference: pwd. The format is in
# docs/dev/reference-format.md.

command pwd {
    area files
    since 1.0.0-beta.1
    capability file
    flags {--root . --allow channels,file}
    synopsis {pwd}
    summary {Gives the working folder of the interpreter.}
    description {
        Gives the absolute path of the working folder, the folder of each relative path. `cd` changes it.

        In a root folder (`ztcl --root DIR`), the path is from the root folder: `/` is the root, and the path of the host above it does not show. With the paths of the host, as tclsh has, it is the path of the host.

        A new interpreter has no `pwd`: the host turns on the capability `file`.
    }
    returns {The path of the working folder.}
    see {cd file}
    example {pwd} /
    example {file mkdir src; cd src; pwd} /src
    error {pwd x} {wrong # args: should be "pwd"} {TCL WRONGARGS}
}
