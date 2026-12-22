# `src/cli`: the `ztcl` program

This folder is the program that you run as `ztcl`. It runs script files, and it has the subcommands: `ztcl run`, `ztcl build`, `ztcl test`, `ztcl init`, and more. The interpreter is a library with no access to the host by default. This program gives it the files, the clock, the terminal, and the environment, as the flags and the user permit.

## How it works

The path of `ztcl hello.tcl`:

1. `main` in `main.zig` calls `runWith`. `runWith` first checks for special starts: a program that `ztcl build` made runs its own payload, and a child process of an isolated thread runs that thread.
2. `runWith` compares the first word with each subcommand. `hello.tcl` is none, so it fills a `Host`, the services of the system, and calls `runHost`.
3. `runHost` makes the interpreter, turns on `clock` and `event`, and reads the flags in a loop, such as `--allow file`.
4. The first word that is no flag is the script. The program reads the file and sets `argv`.
5. `grantLines` reads the lines `#: allow NAME` at the top of the script (`scriptallow.zig`). It asks the user for each capability that the command line did not give.
6. `evalFile` runs the script. After an error, the program prints the message and the trace. When the command needs a capability that is off, `caphint.zig` adds the flag that turns it on.

With no file, a terminal starts the shell of [`../shell/`](../shell/README.md), and other input runs line by line.

## Where to look

| To change | Open |
|---|---|
| A flag of `ztcl` | The loop of `runHost` in `main.zig`, and the text in `usage.zig` |
| A subcommand, or a new one | The file of the command (`runcmd.zig`, `testcmd.zig`, `initcmd.zig`, `benchcmd.zig`, ...), its branch in `runWith`, and `helpText` in `main.zig` |
| `ztcl build` | `buildcmd.zig` for the options, `buildnative.zig` for the file that it writes, `macho.zig` for macOS |
| `ztcl build --strip` and `--aot` | `stripscan.zig` and `stripbuild.zig`, and `buildaot.zig` |
| The files of a new project | `init/tool/` and `init/library/` |
| The project file `ztcl.project` | `project.zig` |
| The question for a capability | `consent.zig` and `scriptallow.zig` |
| `ztcl` with the name `tclsh` | `runTclsh` in `main.zig`, and `tclsh.tcl` |
| The download of runtimes and SDKs | `release.zig` and `runtimes.zig` |
| Commands in Rust or Go of a project | `extbuild.zig` |
| `ztcl avr`, `ztcl c64`, and `ztcl firmware` | `avr.zig`, `c64.zig`, `firmware.zig` |

`ztcl debug`, `ztcl lsp`, and `ztcl code` have their work in other files: `../debug.zig`, `../lsp.zig`, and `../codetools.tcl`.

## What to watch out for

- The files below `init/` are templates. `initcmd.zig` puts them in the program and fills in fields such as `{{name}}`. Their `README.md` files are for the new project, and they do not describe this folder.
- The name of the program has a meaning. As `tclsh`, `tclsh9.1`, or `tclsh8.6`, it turns on the capabilities of tclsh, with `exec` and the network.
- A text of a script or of a project can have control codes for the terminal. Print it through `scriptallow.clean`.
- ztk uses some of these files too, such as `release.zig`, `project.zig`, and `consent.zig`. Keep their functions general.
- `testcmds.zig` and `testcmds_capi.zig` are commands for the Tcl suite only. They exist with `--test-commands`.
- A new subcommand must answer `--help` and `-h`, and fail on an unknown flag. A check tests this.
- The page `docs/cli.md` comes from the help texts. It is not in git.

## How to test it

```sh
zig build test
zig build
./dev check run help tclsh-names stderr cli-table project script-argv
```

`./dev check list` names each check. `./dev check run build-native strip` tests `ztcl build`.

## More

- [projects.md](../../docs/projects.md) and [project-commands.md](../../docs/project-commands.md): `init`, `run`, `test`, and `build` for a user.
- [init-and-packages.md](../../docs/dev/init-and-packages.md): the design of projects.
- [static-build.md](../../docs/dev/static-build.md) and [strip.md](../../docs/strip.md): the programs of `ztcl build`.
