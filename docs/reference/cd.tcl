# The command reference: cd. The format is in
# docs/dev/reference-format.md.

command cd {
    area files
    since 1.0.0-beta.1
    capability file
    flags {--root . --allow channels,file}
    synopsis {cd ?DIR?}
    summary {Changes the working folder of the interpreter.}
    description {
        Makes DIR the working folder: the folder of each relative path of `open`, `file`, `glob`, and `source`. DIR is a path, relative to the old working folder or from the root.

        In a root folder (`ztcl --root DIR`), the working folder stays inside the root: `/` is the root folder, and a path that leaves it is an error. `cd` with no DIR goes to `/` there.

        A new interpreter has no `cd`: the host turns on the capability `file`.
    }
    returns {An empty string.}
    see {pwd file glob}
    argument DIR {
        type path
        optional
        summary {The new working folder.}
    }
    example {file mkdir docs/sub; cd docs; pwd} /docs
    example {cd sub; pwd} /docs/sub
    example {cd ..; pwd} /docs
    example {cd /docs/sub; cd; pwd} / -note {In a root folder, cd with no DIR goes to the root.}
    example {cd docs; close [open a.txt w]; cd /; file exists docs/a.txt} 1 -note {A relative path starts at the working folder.}
    error {cd ..} {couldn't change working directory to "..": permission denied} {POSIX EACCES {permission denied}} -note {The path leaves the root folder.}
    error {cd nope} {couldn't change working directory to "nope": no such file or directory} {POSIX ENOENT {no such file or directory}}
    error {close [open f.txt w]; cd f.txt} {couldn't change working directory to "f.txt": not a directory} {POSIX ENOTDIR {not a directory}}
    error {cd a b} {wrong # args: should be "cd ?dirName?"} {TCL WRONGARGS}
}
