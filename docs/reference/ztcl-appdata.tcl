# The command reference: ztcl::appdata. The format is in
# docs/dev/reference-format.md.

command ztcl::appdata {
    area ztcl
    since 1.0.0-beta.10
    capability file
    flags {--root . --allow file,channels}
    synopsis {ztcl::appdata NAME}
    summary {Gives the data folder of an app for the user, with no env capability.}
    description {
        Gives the data folder of the app NAME for the user: the folder where a program keeps the data of that user. It gives the path and makes no folder. A program makes the folder with `file mkdir` when it needs it.

        The command is not a package: it exists when the embedder turns on the capability `file`, as `file home` does, and the `ztcl` program turns it on with `--allow file`. It needs no `env` capability: it reads the variables of the process itself, and it does not make the array `env` visible.

        With a root folder (`--root DIR`, or `fsroot.setRoot` in Zig), the folder is `/.local/share/NAME` inside the root, the same on each system, and `file home` gives `/` there. In host mode (`fsroot.setHost` in Zig, or no `--root` in the `ztcl` program), the folder follows the system: `$XDG_DATA_HOME/NAME`, or `$HOME/.local/share/NAME` when `XDG_DATA_HOME` is empty or absent, on Linux; `$HOME/Library/Application Support/NAME` on macOS; and `%APPDATA%\NAME`, or `$HOME\AppData\Roaming\NAME` when `APPDATA` is empty or absent, on Windows. An empty variable counts as absent. With no `HOME` (and no `APPDATA` on Windows), the command gives `TCL VALUE PATH HOMELESS`, as `file home` does.

        NAME is one path element: it is not empty, has no `/` and no `\`, and is not `.` or `..`. Another name gives `TCL VALUE PATH NAME`. The examples of this page run in an empty root folder with `--root . --allow file,channels`.
    }
    returns {The path of the data folder of the app.}
    page modules/appdata/
    see {file ztcl::watch}
    argument NAME {
        type string
        summary {The name of the app, one path element.}
    }
    example {ztcl::appdata cardbox} {/.local/share/cardbox}
    example {
        list [ztcl::appdata cardbox] [file exists /.local/share/cardbox]
    } {/.local/share/cardbox 0}
    error {ztcl::appdata} {wrong # args: should be "ztcl::appdata name"} {TCL WRONGARGS}
    error {ztcl::appdata a b} {wrong # args: should be "ztcl::appdata name"} {TCL WRONGARGS}
    error {ztcl::appdata {}} {bad name "": must be one path element} {TCL VALUE PATH NAME}
    error {ztcl::appdata .} {bad name ".": must be one path element} {TCL VALUE PATH NAME}
    error {ztcl::appdata ..} {bad name "..": must be one path element} {TCL VALUE PATH NAME}
    error {ztcl::appdata a/b} {bad name "a/b": must be one path element} {TCL VALUE PATH NAME}
    error {ztcl::appdata {a\b}} {bad name "a\b": must be one path element} {TCL VALUE PATH NAME}
}