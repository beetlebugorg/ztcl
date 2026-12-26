# Projects

`ztcl init` writes a new project: a folder with a project file, the code, the tests, and a README. A project keeps its logic apart from its start script, runs its tests with no capability by default, and lists the capabilities that it needs.

## Make a project

```sh
ztcl init foobar
ztcl init --library github.com/me/foobar
```

The first line writes a command-line tool in the folder `foobar`. The second writes a library in the folder `foobar`, with the import path `github.com/me/foobar`.

| Option | Description |
|---|---|
| `NAME` or `PATH` | The project. The folder and the name are the last element. A name has only `a-z`, `0-9`, `-`, and `_`, and starts with a letter. A path is for a library. |
| `--library` | A library in place of a tool. |
| `--tcl 8.6` or `--tcl 9.1` | The Tcl release of the project. The default is 9.1 for a tool and 8.6 for a library, so that each user of a library can use it. |
| `--force` | Writes into a folder that is not empty. `init` never writes over a file, also with `--force`. |

`init` writes files only. It runs no script, starts no `git init`, and uses no network. It prints each file that it writes.

## A tool

```text
foobar/
  ztcl.project      the project file
  main.tcl          the start: it sources lib/ and has no logic
  lib/foobar.tcl    the logic, with no host access
  tests/foobar.test the tests of the logic
  README.md
  .gitignore
```

Run it from its folder with `ztcl run`. The words after `run` are `argv`:

```sh
cd foobar
ztcl run you
```

```text
hello, you
```

## How ztcl run works

`ztcl run` reads `ztcl.project`, puts `main` and each file below the paths of `files` and `data` into the payload that [`ztcl build`](build.md) writes, and runs it as a built program runs:

- The files are at `//zipfs:/app/`, read-only. `[info script]` is `//zipfs:/app/main.tcl`, so `[file dirname [info script]]` and `source` find the files of the project with no capability.
- `allow` also takes the grants of ztk: `webview`, `chromium`, and `hotkey`. `ztk run` and `ztk bundle` give them to the app. They change nothing in `ztcl run` and `ztcl build`.
- `allow` also takes `native`, a grant of `ztcl build`: it lets the build link commands in Rust into the program ([The mode native](project-commands.md#the-mode-native)). The program gets no capability from it.
- The program has the capabilities of `allow` and no other. With `allow {}`, it cannot open a file of the host, run a program, or open a socket.
- The first run of a project with capabilities puts a question on the terminal before any code of the project runs, as the [capability lines](cli.md) of a script do: the path of the project file, each capability of `allow`, and a warning for each capability that gives the full power of your user account. The answers are `y` (this run), `a` (always), and `n` (no run). "Always" is stored in `~/.ztcl_allow` for the real path of the folder, the capabilities, and the SHA-256 of the code of the project: `main` and each file of `files` and `data`. A copy in another folder gets the question again. A new capability of `allow` gets the question for that capability alone, and the stored capabilities stay given. `exec` includes `env`: a given or stored `exec` covers an added `env` with no question, and the question shows no line for `env` next to the line of `exec`. A capability that leaves `allow` leaves the stored answer too, so it gets the question again when it comes back. Changed code gets the question for each capability again, with a line about the change of the code. A change of the project file outside `allow`, such as its `name`, gets no question.
- The program has the network policy of `net`, as `--net` gives it to a script: `loopback` (the default), `any`, or `allow=` and a list of rules, such as `net {allow=api.example.com:443}`. A policy other than `loopback` gets a line in the question: the hosts of the policy, or a warning for `any`. "Always" stores the policy for the real path of the folder and the code of the project, so a changed policy or changed code gets the question again.
- `ztcl run --allow LIST` gives the capabilities of `LIST` in advance, and `ztcl run --net POLICY` gives the policy of `net` in advance when it is the same policy. They are the answer to the question, in either order. The words after them are `argv`. With no terminal, a run with capabilities or a policy that the store and the flags do not give stops with status 2 and names the flags: `ztcl run --allow clock,socket --net allow=api.example.com:443`.
- The program has the limits of the threads in [`limits`](#the-settings-of-a-program), and the time limit and the environment of `exec_timeout` and `exec_env`. They get no line in the question. A changed `exec_env` counts as changed code, because another `PATH` can start other programs.
- `ztk run` puts the same question, with the same store of answers.
- `ztcl build` puts no question: you build a project of your own, and the program has the capabilities of `allow` by design.
- A file that the project file does not list is not in the payload, so a run fails as the built program does.
- A path of `main`, `files`, or `data` is a relative path with no `..`. An absolute path, or a path with `..`, is an error of `ztcl run` and of `ztcl test`. A symbolic link in a part of the path is an error too, and a link in a folder of the project is not in the payload. A path that is a named pipe, a device, or a socket is an error: each path is a file or a folder. So the payload has only files of the folder of the project. `ztcl build` has no such rule: you build a project of your own.
- No file of the project has the name `.ztcl/manifest`. The program has its manifest at that name in the payload, so `ztcl build` and `ztcl run` stop with an error.
- `ztcl script.tcl` stays as before and reads no project file.

A library has no `main`: run a script of it with `ztcl FILE`. The key `requires`, and the keys `compute` and `mem` of `limits`, are errors of `ztcl run` until the dependencies and these limits of a project come.

## How ztcl build works in a project

`ztcl build` with no script and no `-o`, in the folder of a project, builds the project: `main` is the script, each path of `files` and `data` goes into the program as with `--embed`, and `allow` and `tcl` are the defaults of `--allow` and `--tcl`. The program is `build/NAME`, or `build/NAME.exe` for Windows:

```sh
ztcl build                  # build/hello for this computer
ztcl build --target x86_64-linux-musl
./build/hello               # prints what `ztcl run` prints
```

`--target`, `--aot`, `--allow`, and `--tcl` work as in the full form; `--allow` and `--tcl` replace the values of the project file. A library has no program to build, and `requires` is an error here too.

The keys `net`, `limits`, `exec_timeout`, and `exec_env` go into the program ([The settings of a program](#the-settings-of-a-program)). The build puts no question for them. `ztcl version -m FILE` prints the network policy and the settings of `exec` of a program. A program has the text of `exec_env` in its file, so put no secret in a word `NAME=VALUE`. The word `NAME` has no value in the file: the program reads it from the user at its start.

## The settings of a program

A built program has no `ztcl` flags. These keys of the project file set what the flags set for a script. `ztcl run` gives the program the same settings.

```
net          allow=api.example.com:443
exec_timeout 10000
exec_env     {PATH HOME LANG=C}
limits       {thread-mem 1073741824 threads-process 8}
```

| Key | Flag | Value with no key |
|---|---|---|
| `net` | `--net POLICY` | `loopback` |
| `exec_timeout` | `--exec-timeout MS` | No time limit |
| `exec_env` | `--exec-env NAME=VALUE`, one word of the list for each flag. The word `NAME` alone gives the value of the user | The environment of the user |
| `limits` | A dict of the limit flags of the threads, with no `--` | The defaults of the flags |

No key turns on a capability: `net` needs `socket` in `allow`, and `exec_timeout` and `exec_env` need `exec` ([Run programs](processes.md)). `exec_env {}` gives a program of `exec` no variable.

The keys of `limits` are `threads`, `threads-process`, `thread-compute`, `thread-mem`, `threads-compute`, and `threads-mem`, with the meaning of the `ztcl` flags of the same names ([Threads](threads.md)), and `tensor-threads`, the count of threads of `ztcl::tensor` ([tensor](modules/tensor.md#threads)). A program has 1 tensor thread without it. A limit flag of the command line of `ztcl build` wins over the project. The keys `compute` and `mem` of `limits` are still errors.

## Commands in Rust and Go

A folder of the project with a `Cargo.toml` or a `go.mod` has commands. `ztcl run` and `ztcl build` compile it to WebAssembly and load it before `main`, so its commands are in the namespace `::rust` or `::go` ([Commands in Rust and Go](project-commands.md)).

## A library

```text
foobar/
  ztcl.project        the project file, with the import path
  foobar.tcl          the namespace foobar and its exported commands
  tests/foobar.test   the tests
  examples/hello.tcl  an example that uses the library
  docs/foobar.md      the reference of the commands
  README.md
  LICENSE             BSD-2-Clause, with the year and the owner to fill in
  .gitignore
```

Pick the license of the library before you publish it.

## Test a project

`ztcl test` runs each file `tests/*.test` of the project, in sorted order, or the files that you name:

```sh
ztcl test
ztcl test tests/foobar.test
```

```text
tests/foobar.test:	Total	1	Passed	1	Skipped	0	Failed	0
```

- Each file runs in a new interpreter. By default it has no capability of the host: no file, no channel, no process, no socket, and no event loop. The command `clock` is on, as in each interpreter. The files of the project are at `//zipfs:/app/`, read-only, as in `ztcl run`, so a test file sources the code of the project with `[file dirname [info script]]`.
- The interpreter has the commands of tcltest that a test file uses: `test`, `testConstraint`, `customMatch`, and `cleanupTests`. `test` has both forms: `test NAME DESC BODY RESULT`, and the options `-constraints`, `-setup`, `-body`, `-cleanup`, `-result`, `-returnCodes`, `-match` (`exact`, `glob`, or `regexp`), `-output`, and `-errorOutput`.
- A failed test prints the report of tcltest. An error of a test file counts as a failure of the file. The status is 0 when each test passes, and 1 otherwise.
- With more than one file, a last line `all:` gives the sums.

```tcl
source [file join [file dirname [info script]] .. lib foobar.tcl]

test greet-1 {greet gives a greeting} -body {
    foobar::greet you
} -result {hello, you}

test greet-2 {the output of a proc} -body {
    puts [foobar::greet me]
} -output "hello, me
"
```

### Capabilities for the tests

The key `test_allow` gives the tests capabilities, with the names of `--allow`. The key `allow` of the program gives the tests no capability:

```
test_allow {file channels}
```

- `ztcl test` puts the question of [`ztcl run`](#how-ztcl-run-works) before any code of the project runs. "Always" is stored for the tests alone, with the hash of the files of the project and of the tests, and the name of the folder of `tests`. Changed code, a changed `exec_env`, or another folder of `tests` gets the question again. An answer for the program gives the tests no capability.
- `ztcl test --allow LIST` gives capabilities for one run. It is the answer to the question in advance, and it can add a capability that the project file does not name. The flag comes before the files.
- With no terminal, such as in CI, a run with capabilities that the store and the flag do not give stops with status 2 and names the flag.
- Before the first file, `ztcl test` prints each grant and its source:

```text
capabilities of the tests: file,channels (test_allow of ztcl.project)
```

With `file`, a test reaches the files of your user account, as a program does. The network policy of the tests is always `loopback`. `exec_timeout` and `exec_env` hold for the tests too. The keys `net`, `limits`, `read_only`, and `write` do not.

## The project file

`ztcl.project` is Tcl words: one `key value` pair on each line, with `#` comments. ztcl reads it with the parser of Tcl and runs no command, so a word with `$`, `[`, or a backslash out of braces is an error. A list can have line ends between its elements. A single value with a line end or a NUL is an error.

```tcl
format   1
kind     tool
name     foobar
version  0.1.0
tcl      9.1
main     main.tcl
files    {lib}
allow    {}
tests    tests
requires {}
```

| Key | Value |
|---|---|
| `format` | `1`. |
| `kind` | `tool`, `library`, `app`, or `firmware`. |
| `name` | The name of a tool or an app. |
| `path` | The import path of a library. |
| `version` | `MAJOR.MINOR.PATCH` of a tool or an app. |
| `tcl` | `8.6` or `9.1`. |
| `main` | The first script of a tool, an app, or a firmware. |
| `board` | The board of a firmware, from `ztcl avr boards` ([`ztcl::avr`](modules/avr.md#a-firmware-project)). |
| `files` | The files and folders of the program. |
| `allow` | The capabilities of the program, with the names of `--allow`. |
| `read_only` | The host folders that `file` and channels read, and nothing else, as with `--read-only` ([Limits](limits.md#read-only-folders)). A relative folder is below the folder of the project, so the project file works where it is cloned; `ztcl build` makes it absolute at the time of the build. An app or a tool. |
| `write` | The host folders that `file` and channels read and write, as with `--write`, in the same list as `read_only`. A folder of `read_only` cannot be inside a folder of `write`. Relative folders as for `read_only`. An app or a tool. |
| `exec_env` | The whole environment of each program of `exec`: a list of `NAME`, a variable of the user, and `NAME=VALUE`, such as `{PATH HOME LANG=C}`. `{}` gives a program no variable. With no key, a program gets the array `env`, which starts as the full environment of the user ([Run programs](processes.md#the-environment-in-a-built-program)). The `ztk` program does not read the key. |
| `net` | The network policy of `socket`, as with `--net`: `loopback`, `any`, or `allow=` and a list of rules. An app or a tool. |
| `exec_timeout` | The longest run time of a pipeline of `exec` in milliseconds, as with `--exec-timeout`. 0 is no limit. The value has decimal digits only: `+5` and `1_000` are errors. |
| `limits` | The limits of the threads ([The settings of a program](#the-settings-of-a-program)). An app or a tool. |
| `tests` | The folder of the tests. |
| `test_allow` | The capabilities of the tests of `ztcl test`, with the names of `--allow` ([Capabilities for the tests](#capabilities-for-the-tests)). The default is none. |
| `requires` | The dependencies: an import path and its version. |
| `icon` | The icon of an app: a PNG file. |
| `documents` | The document types of an app: a list of dicts, each with keys such as `name`, `ext`, `mime`, `uti`, `icon`, and `role`. The keys are free: the build of each platform reads the ones it needs. |
| `extensions` | The folders of commands in Rust and Go: a list of dicts with the key `path` ([Commands in Rust and Go](project-commands.md#the-key-extensions)). |
| `targets` | The settings of each platform of an app: a dict of a platform (`macos`, `windows`, `linux`, `web`, `ios`, or `android`) and its keys. The key `documents` of a target takes the place of the list of the project on that platform, and `documents {}` gives that platform no document types. The key `arch` of `macos`, `windows`, and `linux` lists the CPUs of a build, `x64` and `arm64`; with no `arch`, the build is for the CPU of the host. |

A key that ztcl does not know, a key given two times, and a key of another kind of project are errors with their line.

```tcl
documents {
    {name Drawing ext drw mime application/x-drw uti org.example.drw role editor}
}
targets {
    web {documents {}}
}
```

## The rules of a good project

1. The logic is apart from the start script. `lib/` has the model and the rules, and `main.tcl` connects the parts.
2. The tests of the logic need no capability. A test that needs one gets it from `test_allow`.
3. The capabilities are in `allow`, and the template starts with none.
4. The program gets its code from its own files, never from the network at run time.
5. Paths come from `[file dirname [info script]]`, so the same code runs from the project folder and from a program of [`ztcl build`](build.md).
6. The logic uses no clock and no random number without a seed from the caller, so a test gives the same result each time.
7. A library has one namespace, exports its commands, and sets no global variable.

## Next

The dependencies of `requires` come next.
