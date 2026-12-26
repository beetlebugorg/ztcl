# Projects and packages: the design

This page is the design of two linked features: `init`, a command that writes a project, and dependencies that come from a repository of a code host, as in Go. It replaces `ztk new` of the [native UI design of ztk](https://github.com/beetlebugorg/ztk/blob/main/docs/dev/native-mobile-ui.md) (work item 10) and its project file `ztk.app`. The page adds no code. The user approves it before stage 1 starts.

## Contents

- [Summary](#summary)
- [What exists today](#what-exists-today)
- [1. init](#1-init)
- [2. The project file](#2-the-project-file)
- [3. Dependencies](#3-dependencies)
- [4. package require with these names](#4-package-require-with-these-names)
- [5. Security](#5-security)
- [6. The standard library repo](#6-the-standard-library-repo)
- [7. How it fits what exists](#7-how-it-fits-what-exists)
- [8. Open questions](#8-open-questions)

## Summary

- `ztcl init NAME` writes a command-line tool. `ztcl init --library PATH` writes a library. `ztk init NAME` writes a Tk app for the desktop, and `ztk init --platforms ios,macos NAME` writes an app for those platforms. `ztk init --library PATH` writes a library with a UI part. One implementation in ztcl writes each tree. ztk adds its templates to it.
- Each project has one project file, `ztcl.project`. It replaces `ztk.app`. Its text is Tcl words, and the reader parses it with the parser of ztcl and runs no command.
- A dependency is a path such as `beetlebugorg/ztcl-std/base64`: an owner, a repository on GitHub, and a folder in it. A version is a tag with a semantic version, or a pseudo-version for a commit. The selection rule is minimal version selection, as in Go.
- `ztcl.lock` has the commit and a hash of the files of each dependency. A build checks each hash before it embeds the files.
- The commands are `ztcl get`, `ztcl deps tidy`, `download`, `vendor`, `update`, `verify`, `list`, `why`, and `caps`. `ztk` has the same commands from the same code.
- A fetch is a command that the user runs. `package require` never reaches the network. The code of the fetch is in the programs `ztcl` and `ztk` only, and the library, `libztcl`, and the wasm builds do not have it.
- The fetch uses the TLS 1.3 client of ztcl and the zip reader of ztcl. It needs no `git`. `git` is a fallback for other hosts and for SSH.
- A dependency gets no capability that the project file does not grant. Each dependency declares the capabilities that it needs, and `get` shows them. One interpreter cannot limit the capabilities of each package. [Section 5](#5-security) says what is possible.
- The standard library repo is `beetlebugorg/ztcl-std`. tcllib has a permissive license (the license of Tcl), with exceptions in single files. The user decides if the repo has tcllib modules.

## What exists today

These facts are from `main` at the commit of this page, checked with the `ztcl` program of `zig build`.

| Part | State |
|---|---|
| `package` | The full command needs the capability `package`. A build with modules has a small `package` by default (`names`, `present`, `provide`, `require`, `vcompare`, `versions`, `vsatisfies`). It finds the built-in modules of `src/modules.zig` and the names that a script provides. It runs no `ifneeded` script and reads no file (`src/pkg.zig`). |
| Library scripts | `src/tcllib.zig` has `http`, `opt`, `safe`, and `platform` as text in the binary. They need the capability `package`. |
| `pkgIndex.tcl` and `.tm` | `src/library.tcl` has `auto_path`, the `pkgIndex.tcl` search, and `tcl::tm`, with the capability `package` and the file capabilities. |
| Names with a slash | `package provide beetlebugorg/tcldims 1.0` and `package require beetlebugorg/tcldims` work today, with and without the capability `package`. |
| `ztcl build` | Writes one binary with a zip payload. Each file is under `//zipfs:/app/`, read-only. The same input gives the same bytes ([Build a program](../build.md)). `--wasm` and `--component` write WebAssembly with the same `--embed`. |
| `ztk bundle` | Makes an app for each platform from `main.tcl` and a list of files ([ztk cli](https://github.com/beetlebugorg/ztk/blob/main/docs/cli.md)). It reads no project file yet. |
| Zip reader | `src/zipread.zig` and `src/inflate.zig` read stored and deflate entries into the memory of the interpreter, with each read checked. |
| TLS client | `ztcl::tls socket` is a TLS 1.3 client with the roots of the system (`src/tls/`). A `HEAD` request from it to `codeload.github.com` gave `HTTP/1.1 200 OK` and `Content-Type: application/x-gzip`. In the test environment the name lookup of the runner failed ("Name or service not known") and `getent` found the address. The request above went to the address. Stage 3 checks the lookup. |
| GitHub archives | `https://codeload.github.com/OWNER/REPO/zip/REF` gives a zip. The zip comment is the full commit hash, each entry has the commit time, and each path starts with `REPO-REF/`. Checked on `beetlebugorg/ztk-outliner`. |
| Refs over HTTPS | `https://github.com/OWNER/REPO.git/info/refs?service=git-upload-pack` gives each branch and tag with its commit, in pkt-line form. Checked with the same repo. |
| Tests | `package require tcltest` fails in the `ztcl` program. `tools/suite/tcltest.tcl` is a small stand-in of ztcl's own, for the Tcl suites. |
| Per-thread capabilities | `thread::create -caps LIST` gives a thread a subset of the capabilities of its creator ([Threads](../threads.md)). `interp create` gives a child the capabilities of its parent. |

## 1. init

### The commands

```text
ztcl init [--library] [--id ID] [--tcl 8.6|9.0|9.1] [--force] NAME|PATH
ztk  init [--platforms LIST] [--library] [--id ID] [--tcl 8.6|9.1] [--force] NAME|PATH
```

| Option | What it does |
|---|---|
| `NAME` or `PATH` | The project. The folder is the last element: `ztcl init foobar` writes `./foobar`, and `ztcl init --library github.com/me/foobar` writes `./foobar` with the path `github.com/me/foobar` in the project file. A name has only `a-z`, `0-9`, `-`, and `_`, and starts with a letter. |
| `--library` | A library in place of an app. |
| `--platforms LIST` | ztk only. A list of `macos`, `windows`, `linux`, `web`, `ios`, `android`, or `all`. The default is `macos,windows,linux`. |
| `--id ID` | The bundle identifier of an app. The default is `org.example.NAME`, and the README says to change it. |
| `--tcl` | The Tcl release of the project. The default is the default of the program (9.1). |
| `--force` | Writes into a folder that exists and is not empty. Without it, that is an error. `init` never writes over a file that exists, also with `--force`. |

`init` writes files only. It runs no script of the template, it starts no `git init`, and it uses no network. It prints each file that it writes and the next three commands.

### Which program owns init

| Option | For | Against |
|---|---|---|
| ztcl only | One command. | ztcl has no Tk, so the app templates have UI code that ztcl cannot run or test. |
| ztk only | The apps are in ztk. | A ztcl user with no UI gets no tool, and the library template is the same. |
| Both, with one implementation in ztcl | Each program has the templates that it can run and test. The code that writes a tree, checks a name, and fills the fields is one copy. | ztk must keep its templates in step with the ztcl code. |

The choice is both, with one implementation. ztk links ztcl as a Zig package (`build.zig.zon` of ztk). ztcl has `src/cli/init.zig`: the template table, the fill of the fields, and the write. ztcl adds the templates `tool` and `library`. ztk adds `app` and `ui-library`, and passes them to the same function. `ztk init --library` without a UI part is not a form: a library with no Tk is a ztcl library, and `ztk init --library` says so in its usage text.

### The rules of a good project

The templates follow these rules. The page "Projects" of the docs has the same rules for the user.

1. Logic is apart from UI. `lib/` has the model, the storage, and the rules, with no Tk command and no `ztk::` UI command. Each UI file is in `ui/`, one file for each family of UI.
2. The tests run headless. `ztcl test` runs `tests/*.test` with no capability. For an app, the tests of `lib/` run in `ztcl`, and the tests of `ui/tk.tcl` run in `ztk --headless`.
3. Capabilities are declared. The key `allow` of the project file lists each capability of the app. A template starts with an empty list. `ztcl run`, `ztcl build`, `ztk run`, and `ztk bundle` grant this list and no other capability.
4. No network at run time. Each dependency is in the project file and the lock file. The app gets its code from its own payload.
5. `main.tcl` connects the parts. It sources `lib/`, picks the UI, and starts it. It has no logic.
6. Paths come from `[file dirname [info script]]`. So the same code runs from the project folder and from `//zipfs:/app/`.
7. The logic is deterministic. `lib/` uses no clock and no random number without a seed from the caller. So a test gives the same result on each run.
8. A library has one namespace, the last element of its path, and exports its commands with `namespace export`. It sets no global variable.
9. The project file and the lock file go into version control. The build output does not.

### The trees

#### ztcl init foobar (a command-line tool)

```text
foobar/
  ztcl.project
  main.tcl
  lib/
    foobar.tcl
  tests/
    foobar.test
  README.md
  .gitignore
```

`ztcl.project`:

```tcl
# The project file. ztcl reads it with no command run.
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
made-by  {ztcl 1.0.0-beta.4 tool 1}
```

`main.tcl`:

```tcl
# foobar: the start of the program. The logic is in lib/foobar.tcl.
source [file join [file dirname [info script]] lib foobar.tcl]
puts [foobar::greet [expr {[llength $argv] ? [lindex $argv 0] : "world"}]]
```

`lib/foobar.tcl`:

```tcl
# The logic of foobar. It uses no host access.
namespace eval foobar {
    namespace export greet
}
proc foobar::greet {who} {
    return "hello, $who"
}
```

`tests/foobar.test`:

```tcl
source [file join [file dirname [info script]] .. lib foobar.tcl]
test greet-1 {greet gives a greeting} -body {
    foobar::greet you
} -result {hello, you}
```

`.gitignore`:

```text
/build/
```

`README.md` has the name, one line for each command (`ztcl run`, `ztcl test`, `ztcl build`), the meaning of each file, and a link to the page "Projects".

#### ztcl init --library github.com/me/foobar

```text
foobar/
  ztcl.project
  foobar.tcl
  tests/
    foobar.test
  examples/
    hello.tcl
  docs/
    foobar.md
  README.md
  LICENSE
  .gitignore
```

`ztcl.project`:

```tcl
format   1
kind     library
path     github.com/me/foobar
provides {foobar}
tcl      8.6
files    {foobar.tcl}
allow    {}
tests    tests
requires {}
made-by  {ztcl 1.0.0-beta.4 library 1}
```

`foobar.tcl` has the namespace `foobar` with one exported command. `examples/hello.tcl` is a script for `ztcl run examples/hello.tcl` that does `package require github.com/me/foobar` and calls the command: `ztcl run` of a library resolves its own path to its own folder. `docs/foobar.md` has the reference entry of the command in the format of [the reference](reference.md). `LICENSE` has the text of BSD-2-Clause with the year and the placeholder `OWNER`, and the README says to pick a license. `tcl 8.6` is the default of a library, so that each user of the library can use it.

#### ztk init --platforms ios,macos foobar

```text
foobar/
  ztcl.project
  main.tcl
  lib/
    model.tcl
  ui/
    tk.tcl
    ios.tcl
  icons/
    app.png
  tests/
    model.test
    ui-tk.test
  README.md
  .gitignore
```

`ztcl.project`:

```tcl
# The project file. ztk reads it with no command run.
format   1
kind     app
name     Foobar
id       org.example.foobar
version  0.1.0
tcl      9.1
main     main.tcl
icon     icons/app.png
files    {lib}
allow    {}
tests    tests
targets {
    macos {files {ui/tk.tcl}}
    ios   {files {ui/ios.tcl} devices {iphone ipad} orientations {portrait landscape}}
}
requires {}
made-by  {ztk 1.0.0-beta.4 app 1}
```

`main.tcl`:

```tcl
# Foobar: picks the UI of the platform and starts it.
set here [file dirname [info script]]
source [file join $here lib model.tcl]
switch [ztk::platform os] {
    ios     {source [file join $here ui ios.tcl]}
    android {source [file join $here ui android.tcl]}
    default {source [file join $here ui tk.tcl]}
}
ui::start [ztk::platform form]
```

`lib/model.tcl` is the model of the native UI design: a list of items, `model::add`, `model::rename`, and the observer `model::watch` with notices after idle. `ui/tk.tcl` shows the list in a `ttk::treeview` with an entry and an Add button. `ui/ios.tcl` shows the same list with `ztk::ios::ListScreen` in a `ztk::ios::NavigationStack`, in the style (c) of the native UI design. `tests/model.test` tests `lib/` in `ztcl`. `tests/ui-tk.test` runs in `ztk --headless`: it adds an item through the entry and checks the row of the tree. `icons/app.png` is a plain square of 1,024 pixels, which the template has in the binary. `.gitignore`:

```text
/build/
*.ipa
*.apk
*.aab
```

The template waits for these items of ztk: `ztk::platform` (work item 9) and the native iOS classes (items 1 to 7). Until then `ui/ios.tcl` is absent from the template. Two files of the native UI design wait for later items: `msgs/` for `msgcat` (item 11) and `actions.tcl` for `action define` (item 13). The template adds each one in a new template version when its item is done.

#### ztk init foobar (the default platforms)

```text
foobar/
  ztcl.project
  main.tcl
  lib/
    model.tcl
  ui/
    tk.tcl
  icons/
    app.png
  tests/
    model.test
    ui-tk.test
  README.md
  .gitignore
```

The `targets` key is:

```tcl
targets {
    macos   {files {ui/tk.tcl}}
    windows {files {ui/tk.tcl}}
    linux   {files {ui/tk.tcl} desktop 1}
}
```

`main.tcl` has the `switch` of the case above with only the `default` branch. With `--platforms all`, the tree has `ui/ios.tcl` and `ui/android.tcl`, and `targets` has the five platforms and `web`. `web` uses `ui/tk.tcl`.

#### ztk init --library foobar

A library with a model part and a Tk part:

```text
foobar/
  ztcl.project
  foobar.tcl
  tk/
    ztcl.project
    foobar-tk.tcl
  tests/
    foobar.test
    tk.test
  examples/
    demo.tcl
  docs/
    foobar.md
  README.md
  LICENSE
  .gitignore
```

The root is the package `foobar` with no Tk. `tk/` is the package `foobar/tk`, a widget that shows the data of `foobar`. Its project file has `requires {foobar v0.0.0}` and `allow {}`. A user of the library who has no UI requires only `foobar`. This split is rule 1 for a library. `examples/demo.tcl` runs with `ztk run examples/demo.tcl`.

### Templates stay in step with the tools

- Each template is a folder in the source: `src/cli/init/tool/`, `src/cli/init/library/` in ztcl, and `src/init/app/`, `src/init/ui-library/` in ztk. `@embedFile` puts each file into the binary, so `init` reads no file of an install.
- The fill replaces five fields and no other text: `{{name}}`, `{{Name}}`, `{{path}}`, `{{id}}`, and `{{version}}` (the version of the program). It runs no Tcl. A template file with another `{{` is an error of the build of ztcl.
- Each template has a number. The key `made-by` of the project file has the program, its version, the template, and its number. A change to a template increments the number. A later tool can then say which template made a project.
- `init` writes a new project only. There is no command that changes a project to a new template version ([open question 6](#8-open-questions)).

### The test of the templates

`zig build test-init` in ztcl, and the same step in ztk, does these steps for each template and each value of `--platforms` that the host can build:

1. `init` into a new folder below the cache of the build.
2. Compares the list of files and the text of each file with a golden copy in `tests/init/`. A change to a template changes the golden copy in the same commit.
3. `ztcl test` (or `ztk test`) in the folder: each test passes.
4. `ztcl run` with its output compared, or `ztk run --headless --exit-after-frames 2` with exit status 0.
5. `ztcl build` or `ztk bundle` for the host target, then a run of the result with its output compared.
6. On a macOS host, `ztk bundle --target aarch64-ios-simulator` and a run in the Simulator with `ZTK_TEST_SCRIPT`. On a host with the Android emulator, the same with `--target x86_64-linux-android`.

CI runs steps 1 to 5 on each desktop target, and step 6 where the CI has the device tools.

## 2. The project file

### The name

| Name | For | Against |
|---|---|---|
| `ztk.app` (the native UI design) | Approved for apps. | A ztcl tool and a library also need the file, and `ztk.app` is wrong for them. |
| `project.tcl` | Familiar extension. | It looks like a script, and a user can `source` it. The reader must never run it. |
| `ztcl.mod` | Short, as `go.mod`. | It has app settings too, and the word "mod" is used for the built-in modules of ztcl. |
| `ztcl.project` | One name for each kind. The ztcl prefix says which tool reads it. | Longer. ztk users see the name of ztcl. |

The choice is `ztcl.project`. ztk is built on ztcl, and the dependencies and the tests are features of ztcl. `ztk.app` is not implemented, so no project has it, and the native UI design changes its name in a follow-up PR of ztk.

### The format

| Option | For | Against |
|---|---|---|
| A Tcl dict, read with no command run (the approved direction) | Tcl users read it at once. No new parser. | A dict has no comments. |
| Tcl words in the form `key value`, one pair on each line, read by the parser of ztcl with no command run | The text of a dict with one pair on each line is valid. It has `#` comments. The parser exists. | A user can think that it runs. |
| TOML or JSON | Known by tools of other languages. | A new parser (TOML), or no comments (JSON). Neither is Tcl. |

The choice is the second form, a superset of the approved dict. The reader uses the script parser of ztcl to split the file into commands and words, and runs no command. Each command must have exactly two words: a key and a value. A word with `$`, a `[` command, or a backslash substitution other than in braces is an error ("the project file has a substitution in KEY"). A key that is given two times is an error. A key that the reader does not know is an error in `format 1`, so a typing error is found at once. A value that is a dict (`targets`, `requires`) is parsed as a Tcl list with an even count of elements, with no comments inside it.

### The keys

| Key | Kinds | Value |
|---|---|---|
| `format` | each | `1`. A later format increments it, and a tool that reads an older number gives an error that names the version of the tool that it needs. |
| `kind` | each | `app` (with a UI), `tool` (a command-line program), or `library`. |
| `name` | app, tool | The name of the program and of the app. |
| `path` | library | The import path of the library: [the paths](#the-import-path). It must match the path that a user of the library gives. An app or a tool can have a path too, so a library in the same repo can require it. |
| `provides` | library | The names for `package require`, each with an optional Tcl version: `{foobar}` or `{base64 2.6.1 base64::encode 2.6.1}`. The path itself is always a name. The default version of each name is the version of the tag ([versions](#versions)). |
| `id` | app | The bundle identifier, as `org.example.foobar`. |
| `version` | app, tool | The version of the program: `MAJOR.MINOR.PATCH`. A library has no version key: its tag is the version. |
| `tcl` | each | `8.6` or `9.1`. For an app or a tool, the Tcl release of the run. For a library, the lowest release that it supports. |
| `main` | app, tool | The first script. |
| `files` | each | The files and folders of the payload, after `main`. For a library, the files to source, in order. A `.tm` file is a valid entry. |
| `data` | each | Files and folders that go into the payload and are not sourced. |
| `allow` | each | For an app or a tool, the capabilities of the run, with the names of `--allow`. For a library, the capabilities that it needs. |
| `net` | app, tool | The network policy of `socket`, as `--net`. Default `loopback`. |
| `limits` | app, tool | A dict of `compute`, `mem`, and `threads`, as the flags of the `ztcl` program. |
| `tests` | each | The folder of the tests. Default `tests`. |
| `test_allow` | app, tool, library | The capabilities of the tests of `ztcl test`, with the names of `--allow`. Default none. The key `allow` gives the tests no capability. |
| `icon` | app | A square PNG of 1,024 pixels or less. |
| `targets` | app, tool | A dict of a platform to a dict of its settings: below. |
| `requires` | each | A dict of an import path to a version: [dependencies](#3-dependencies). |
| `replace` | app, tool, library | A dict of an import path to a local folder, for work on two projects at once. A dependency's `replace` has no effect, as in Go. |
| `license` | library | An SPDX identifier, as `BSD-2-Clause` or `TCL`, and the license file: `{TCL license.terms}`. |
| `made-by` | each | The program, its version, the template, and its number. Information only. |

The keys of each target:

| Key | Targets | Value |
|---|---|---|
| `files` | each | More files for this target only. |
| `allow` | each | More capabilities for this target only. |
| `desktop` | linux | `1` writes the `.desktop` file, as `ztk bundle --desktop`. |
| `devices` | ios | `iphone`, `ipad`, or both. |
| `orientations` | ios, android | `portrait`, `landscape`, or both. |
| `usage` | ios | A dict of a permission to its text for `Info.plist`, as `{camera "Foobar scans codes."}` ([iOS first-class](https://github.com/beetlebugorg/ztk/blob/main/docs/dev/ios-first-class.md), phase 1 item 3). |
| `schemes` | ios, android | The URL schemes of the app. |
| `documents` | ios, android | The document types: a list of dicts with `name`, `ext`, and `mime`. |
| `permissions` | android | The permissions of the manifest, each with its text. |
| `version-code` | android | The version code. Default 1. |
| `display-name` | ios, android | The name under the icon. Default `name`. |
| `menu-bar-only` | macos | `1` for an app with no Dock icon. |
| `console` | windows | `1` for a program with a console window. |
| `background` | ios, android | `audio`: the sound of `ztcl::audio` goes on with the app in the background. It needs the capability `audio`. On iOS, `ztk bundle` writes `UIBackgroundModes` `audio` into `Info.plist`; App Review rejects that key for an app that plays no sound in the background. |

The flags of `ztk bundle` and `ztcl build` stay. A flag on the command line has precedence over the key of the file. `ztk bundle` with no file argument reads `ztcl.project` in the current folder, as the native UI design says for `ztk.app`. Signing identities, keys, and profiles are never keys of the file. They stay flags and environment variables, so no secret goes into version control.

## 3. Dependencies

### The import path

A path names a folder in a repository: `HOST/OWNER/REPO/SUB/...`.

| Form | Means |
|---|---|
| `beetlebugorg/ztcl-std/base64` | `github.com/beetlebugorg/ztcl-std`, folder `base64`. A path whose first element has no dot is on GitHub. |
| `github.com/beetlebugorg/ztcl-std/base64` | The same. The lock file and the error texts always use the full form. |
| `codeberg.org/me/repo/sub` | A known host: the repo is the third element. |
| `gitlab.com/group/sub/repo.git/pkg` | A host with nested groups. The element that ends in `.git` is the repo. Without `.git`, the repo is the third element. |
| `git.example.com/me/repo` | Another host: the fetch uses `git` ([the fetch](#how-a-fetch-happens)). |

- The first element has no dot only for GitHub. GitHub owner names have no dot, so the short form is not ambiguous. The short form for another host is not allowed: a short form always means one host, and a second meaning is a source of confusion.
- An element has only `A-Z`, `a-z`, `0-9`, `.`, `-`, and `_`. No element is empty, `.`, or `..`. A path is at most 255 bytes.
- The host and the owner compare with no case, as GitHub does. Two paths in one project that differ only in case are an error.
- A path is a name for `package require`, as written in the project file. A classic name, such as `base64` or `struct::list`, has no slash.

### Versions

- A version is a tag of the repo with a semantic version: `v1.2.0`, `v2.0.0-beta.1`. All packages of one repo have the version of the repo.
- A commit is a pseudo-version, as in Go: `v0.0.0-20261127223900-6f55810eb1a1`. The time is the commit time (UTC) and the hash is the first 12 hex digits of the commit. After a tag `vX.Y.Z`, it is `vX.Y.(Z+1)-0.TIME-HASH`. The time comes from the times of the zip entries, which GitHub sets to the commit time (checked), or from `git log` in the fallback. `ztcl get PATH@COMMIT` and `ztcl get PATH@BRANCH` write the pseudo-version. A branch name never goes into the project file.
- The Tcl version of a name is the release part of the tag: `v1.2.0` is `1.2.0`. A pre-release `-alpha.N` is `1.2.0aN` in Tcl, and `-beta.N` is `1.2.0bN`. Another pre-release and a pseudo-version give the release part of their base. `provides` can give a Tcl version of its own, for a tcllib module with its own version (base64 2.6.1).

### The selection rule

| Option | For | Against |
|---|---|---|
| Minimal version selection (Go) | No solver. The result depends only on the project files, and a new release elsewhere does not change it. A build is the same without the lock. | Users must run `update` to get a fix. Two major versions of one repo cannot be in one app. |
| The highest version that each requirement allows (npm, Cargo) | Fixes come at once. | A SAT solver, ranges in each file, and a build that changes when a release appears. The lock is then the only defense. |
| One version for each repo, an error on each difference | Simplest. | Each project must agree on each version by hand. Two libraries that need two patch versions break the build. |

The choice is minimal version selection. A requirement `path v1.2.0` means "v1.2.0 or later". The selected version of a repo is the highest of the requirements of the project and of each selected dependency, as the graph walk finds them. Different major versions of one repo are an error that names each requirer:

```text
ztcl: github.com/a/x needs github.com/z/lib v1.4.0, and github.com/b/y needs github.com/z/lib v2.1.0.
One app has one major version of a repo. Update github.com/a/x, or ask its owner for a release on v2.
```

Go puts the major version into the path (`/v2`). That gives two copies of one library in one interpreter, with one namespace. Tcl namespaces are global, so two copies of one library break each other. One major version in each app is the rule.

### The lock file

`ztcl.lock`, next to the project file. `ztcl get`, `tidy`, and `update` write it. A user never edits it. One line for each package folder:

```text
# ztcl.lock: written by ztcl. Do not edit.
github.com/beetlebugorg/ztcl-std/base64 v1.2.0 6f55810eb1a1cd595968c4d8da684863ceda6737 z1:7Q2xWbR8n0w6Yq9mZ4dJm2c3hX5pLkV1uT0sA8fGe1E=
github.com/beetlebugorg/ztcl-std/md5 v1.2.0 6f55810eb1a1cd595968c4d8da684863ceda6737 z1:Lr3mJd0xQ9vB2nH8sK4tY6pF1wZ7cE5aG0uI3oN9sXk=
github.com/me/dims v0.3.1 0c1f2e8d77a1b6c4f0e9d3a2b5c8e7f6a1d0c9b8 z1:Wm6dY0r1sP3kT9bN2hQ5xL8vC4fJ7gA1zE0uR6iO3nM=
```

The words are the path, the version, the full commit hash, and the hash of the files. The hashes above show the form and are not real.

The hash `z1:` is the SHA-256 of a summary, in base64. The summary has one line for each file of the package folder, sorted by path in byte order: the hex SHA-256 of the file, two spaces, the path relative to the folder, and a newline. The file `ztcl.project` of the folder is in the summary. Go's `h1:` hash has the same form, and the reference page credits it. The hash covers one package folder and not the whole repo, so a `vendor/` folder with only the used folders checks against the same lines.

- The commit detects a moved tag: a tag that now names another commit is an error before the download.
- The hash detects a changed archive and a changed cache.
- A requirement that has no line, or a line that no requirement uses, makes `ztcl build` and `ztcl run` fail with the text "the lock file is not current: run ztcl deps tidy". Only `get`, `tidy`, and `update` change the lock.

### The commands

`ztk` has each command with the same code. `ztcl get` is a short form of `ztcl deps get`.

| Command | What it does |
|---|---|
| `ztcl get PATH[@VERSION]` | Adds or changes a requirement. The version is a tag, `latest` (the highest tag with no pre-release, the default), a commit, or a branch (which becomes a pseudo-version). It fetches the new code and its dependencies into the cache, writes the project file and the lock, and prints the summary of [approval](#capabilities-and-approval). `PATH@none` removes the requirement. |
| `ztcl deps tidy` | Adds each requirement that a `package require` of the project needs and that a dependency provides, removes each unused one, and writes the lock. It reads the scripts with the scanner of `--strip` (`src/cli/stripscan.zig`). A name in a dynamic `package require $x` needs the requirement by hand. |
| `ztcl deps download` | Fills the cache from the lock and checks each hash. For CI. It changes no file of the project. |
| `ztcl deps vendor` | Copies each locked package folder to `vendor/HOST/OWNER/REPO@VERSION/SUB/` and writes `vendor/ztcl.lock`, a copy of the lock. |
| `ztcl deps update [PATH...]` | Sets each requirement (or the ones given) to its latest tag in the same major version, and prints each change and each new capability. |
| `ztcl deps verify` | Computes the hash of each package folder in the cache, or in `vendor/`, and compares it with the lock. With `--refetch`, it downloads each one again and compares. |
| `ztcl deps list [-json]` | Gives each selected package: the path, the version, the commit, the names that it provides, the capabilities that it declares, and its license. |
| `ztcl deps why PATH` | Gives the chain of requirements from the project to the package. |
| `ztcl deps caps` | Gives each capability that the dependencies declare, with the packages of each one, and the capabilities of `allow` that no dependency and no script of the project uses. |
| `ztcl run [--ios\|--android] [ARGS]` | Runs `main` of the project with `allow`, `net`, `limits`, `tcl`, and the dependencies of the lock. `ztcl script.tcl` stays as it is today and reads no project file. |
| `ztcl test [--allow LIST] [FILE...]` | Runs the files of `tests`, each in a new interpreter with the capabilities of the key `test_allow` and of `--allow`, and with none by default ([open question 4](#8-open-questions)), with the dependencies of the lock. |

### Where fetched code lives

- The cache of the user: `$ZTCL_CACHE`, else `$XDG_CACHE_HOME/ztcl` or `~/.cache/ztcl` on Linux, `~/Library/Caches/ztcl` on macOS, and `%LOCALAPPDATA%\ztcl` on Windows. Below it, `pkg/HOST/OWNER/REPO@VERSION/` has the files of the repo, and `download/HOST/OWNER/REPO/VERSION.zip` has the archive and `VERSION.info` its commit. Each file in the cache is read-only.
- `vendor/` in the project, after `ztcl deps vendor`. When `vendor/` exists, `run`, `test`, `build`, and `bundle` use it and never read the cache. `vendor/ztcl.lock` must equal `ztcl.lock`, else the build fails with "vendor/ is not current: run ztcl deps vendor".
- A folder of `replace` is used as it is. Its line in the lock has the version `local` and no hash. `ztcl build` prints one line for each local replace, and `verify` reports it.

### Into the app

`ztcl build` and `ztk bundle` with a project file do these steps:

1. Read the project file and the lock. Check that the lock is current.
2. For each locked package folder, compute the hash in the cache or `vendor/`, and compare it with the lock. A difference stops the build. A folder that is absent stops the build with "github.com/... v1.2.0 is not in the cache: run ztcl deps download". A build never fetches.
3. Put each folder at `//zipfs:/app/deps/HOST/OWNER/REPO/SUB/`, and write `//zipfs:/app/deps.index`: one Tcl dict that maps each name of `provides` (and each path) to its folder, its files, its Tcl version, and its capabilities. The files go in sorted order, so the build stays the same bytes for the same input.
4. Grant the capabilities of `allow`.

The `ztcl` program reads `deps.index` at the start and gives it to the interpreter as a Zig table (`Interp.deps`). A script cannot change the table. `ztcl run` builds the same table from the cache or `vendor/` and mounts each folder read-only at the same path, so a run and a build see the same paths.

### Offline work

`run`, `test`, `build`, and `bundle` never use the network. With `ZTCL_OFFLINE=1` or `--offline`, `get`, `tidy`, and `update` use only the cache, and a version that is not in it is an error. With `vendor/` in version control, a clone builds with no cache and no network.

### Private repos

- The credential comes from the environment or from the tools of the user. In order: `GH_TOKEN` or `GITHUB_TOKEN` for `github.com`, `ZTCL_TOKEN_HOST` (with the dots of the host as `_`) for another host, the file `~/.netrc`, then `git credential fill` when `git` is on the `PATH`.
- A credential never goes into the project file, the lock, the cache, `vendor/`, or an error text. The fetch sends it only to the host of the path, over TLS, and never on a redirect to another host.
- `ZTCL_PRIVATE=github.com/myorg/*` lists path patterns that never go to a mirror or a checksum database, for a later stage that has one.

### How a fetch happens

| Option | For | Against |
|---|---|---|
| ztcl's own TLS client and HTTP/1.1, against the archive URL of the host | No external tool on any host, Windows too. Fixed limits on each byte. The zip reader exists and is checked. The code is ours to review. | Each host has its own archive URL. A proxy, HTTP/2, and SSH are absent. |
| `git` | Each host, SSH, and the credentials of the user. | An external program with its own history of bugs on hostile repos. Versions differ. Windows users often have no `git`. A clone has the whole history. |
| `std.http.Client` of Zig | In the standard library. | A second TLS stack in the binary, with its own trust code. |

The choice is the own client by default, with `git` as a fallback. The steps:

1. Resolve: GET `https://HOST/OWNER/REPO.git/info/refs?service=git-upload-pack`. Parse the pkt-lines: each `refs/tags/v*` with its commit, and the peeled `^{}` line of an annotated tag. This works on GitHub, GitLab, Codeberg, and other git hosts over HTTPS with the same code.
2. Download: GitHub `https://codeload.github.com/OWNER/REPO/zip/COMMIT`, GitLab `https://gitlab.com/PATH/-/archive/COMMIT/REPO-COMMIT.zip`, Gitea and Codeberg `https://HOST/OWNER/REPO/archive/COMMIT.zip`. The fetch asks by commit, never by tag, so a moved tag cannot change the bytes after step 1.
3. Check: on GitHub, the zip comment must equal the commit.
4. Unpack into a new folder in the cache, with the rules of [path safety](#path-safety). Remove the first element of each path (`REPO-COMMIT/`).
5. Hash each package folder and compare with the lock, or write the lock line.
6. Move the folder to its final name in one rename, so a stopped fetch leaves no half folder.

`git` is the path for a host with no known archive form, for an SSH URL (`ZTCL_GIT_SSH=1`), and for each host with `ZTCL_GIT=1`. The fallback runs `git -c core.hooksPath= -c protocol.file.allow=never clone --no-checkout --filter=blob:none`, then `git archive COMMIT` into the same unpack of step 4. A clone runs no hook of the repo, and submodules are not fetched.

The fetch follows at most three redirects, each to HTTPS. It has a limit on the time of each read and on the size of each response. `HTTPS_PROXY` with `CONNECT` is in stage 6.

## 4. package require with these names

### The resolution

`package require ?-exact? NAME ?VERSION ...?` looks in this order:

1. A name that a script already provided.
2. The built-in modules of `src/modules.zig`. A dependency cannot use a built-in name.
3. The table of the dependencies (`Interp.deps`), from the lock of the project. This is step 3 of the small `package` and of the full command.
4. With the capability `package`: the `ifneeded` scripts, `src/tcllib.zig`, `auto_path`, and `tcl::tm`, as today.

For `package require beetlebugorg/tcldims`: the table has the key `github.com/beetlebugorg/tcldims` from the lock. The command first writes the short form in its full form, so the two forms find one entry. Then:

1. It compares the capabilities that the package declares with the capabilities of the interpreter. A difference is the error `package github.com/beetlebugorg/tcldims needs the capability socket, and the app does not allow it`.
2. It checks `VERSION` with the Tcl version of the package, by the rules of `package vsatisfies`. A miss is the error of Tcl. The lock selects the version, and `package require` only checks it.
3. It checks the `tcl` key of the package with the release of the interpreter.
4. It sources each file of `files` from the read-only mount, at the global level, with the compute limit, the memory limit, and the nesting limits of the interpreter. `info script` gives the path in the mount, so `[file dirname [info script]]` works. The mount is readable with no capability, as `//zipfs:/app/` of a built program.
5. It provides each name of `provides` that the files did not provide.

A name that is not in the table, in a project with a project file, is the error:

```text
can't find package beetlebugorg/tcldims: the project does not require it. Run: ztcl get beetlebugorg/tcldims
```

The error names the command. It does not fetch. With no project file, the error of Tcl stays as it is.

A classic name finds a dependency through `provides`. A project that requires `beetlebugorg/ztcl-std/base64` can say `package require base64`, so old code runs with no change. Two dependencies that provide one name are an error of `get` and `tidy` that names both. No rule picks one.

### Several packages in one repo

Each folder with a `ztcl.project` of `kind library` is one package. A repo can have one at the root, many in folders, or both:

```text
ztcl-std/
  README.md
  LICENSE
  base64/
    ztcl.project
    base64.tcl
    tests/base64.test
  md5/
    ztcl.project
    md5.tcl
  struct/list/
    ztcl.project
    list.tcl
```

The package definition is the project file of [section 2](#2-the-project-file) with `kind library`. A user of the package reads these keys: `path`, `provides`, `tcl`, `files`, `data`, `allow`, `requires`, and `license`. The keys `tests`, `replace`, and `made-by` are for the author. `base64/ztcl.project`:

```tcl
format   1
kind     library
path     github.com/beetlebugorg/ztcl-std/base64
provides {base64 2.6.1}
tcl      8.6
files    {base64.tcl}
allow    {}
requires {}
license  {BSD-2-Clause ../LICENSE}
```

Rules for a package folder:

- The key `path` must equal the path of its location. A difference is an error of `get`. This stops a fork that keeps the path of its origin.
- The files of `files` and `data` are in the folder. The mount of a package has only its folder, so `source ../x.tcl` fails. Code that two packages share is a third package.
- A requirement of a package in the same repo, with no version (`requires {github.com/beetlebugorg/ztcl-std/base64 {}}`), means the same version as the repo.
- A package has Tcl files and data files only. `load` of a file in a mount of a dependency is an error, also with the capability `cext`: C code runs outside the sandbox. A `.wasm` file for `ztcl::wasm` is data and is allowed.

### Classic packages

- A `.tm` file is a valid entry of `files`. Its name and version come from the file name, as in `tcl::tm`.
- A repo with a `pkgIndex.tcl` and no `ztcl.project`: `get` reads the index as text. When each command of it has the common form `package ifneeded NAME VERSION [list source [file join $dir FILE]]`, `get` makes the table entry from it and runs no part of it. Another form is the error "the repo has no ztcl.project, and its pkgIndex.tcl is not in the simple form: add a ztcl.project". The standard library repo has a project file for each package that it has.
- `auto_path`, `pkgIndex.tcl`, and `tcl::tm` with the capability `package` stay as they are, and they are apart from the dependencies.

## 5. Security

The main promise of ztcl is the sandbox. A dependency is code of another person in the app, so this feature is a supply chain. These are the rules.

### The rules

1. **No network at run time.** A fetch is a step of development and of the build: the developer runs `ztcl get` or `ztcl deps download`, and the build embeds the files. An app never fetches. `package require` has no fetch code path. The fetch is in `src/cli/` of the programs `ztcl` and `ztk` only. `libztcl`, the Zig library, and each wasm build do not contain it, and a test checks that their binaries have no symbol of the fetch. A script cannot start a fetch, also with each capability on: `exec ztcl get` is the only way, and `exec` is a capability that the user grants. Rule 3 of AGENTS.md holds.
2. **Hashes are checked before code loads.** `ztcl run`, `test`, `build`, and `bundle` compute the hash of each package folder and compare it with the lock before the first `source`. A built app has the files in its payload, so its check is the check of the build.
3. **A dependency is untrusted code.** At run time a package loads as in Tcl: `package require` sources it into the interpreter of the app, so it has the capabilities of the app and no more. Each package declares its capabilities in `allow`, and `package require` refuses a package that needs a capability that the interpreter does not have. The run time stays compatible with Tcl ([run-time capabilities](#run-time-capabilities-of-a-package)).
4. **A fetch is data only.** A fetch and a resolve write files and read them. They run no code of the package: no hook, no `pkgIndex.tcl`, no Makefile, and no test. The project file of a dependency is read by the parser of `src/cli/project.zig`, and never run: a word with `$`, `[`, `{*}`, or a backslash out of braces is an error, so the file cannot hide a command. The format has no key for a script that runs at get, build, or load time.
5. **Path safety at unpack** (below).
6. **Full paths in each record.** The lock, `list`, and each message use the full path with the host and the owner.
7. **The owner of the app approves each capability.** No command adds a capability to `allow` of the project. The user edits the file.
8. **The network of a fetch is an allowlist.** The fetch runs with the network policy of an embedder (`--net`): an allowlist of the named hosts of the paths in the graph and their archive hosts (for GitHub, `github.com` and `codeload.github.com`), on port 443 only. Each other host, each address of the local network, and each redirect to another host is refused by the policy check of `sys.resolve` before a connection.
9. **The hash comes before the unpack.** The lock has the SHA-256 of each archive, as well as the hash of each package folder. A fetch with a lock line compares the SHA-256 of the downloaded bytes with it, and a difference stops the fetch before one entry is read. The first fetch of a version has no line to compare with (trust on first use, [what is not solved](#what-is-not-solved)): it writes the line, and its unpack still runs in the sandbox of rule 10.
10. **The unpack runs in a sandbox.** The archive is hostile input to the zip reader and the inflate. The unpack runs in an isolated thread (`thread::create -isolation process`, and `-isolation vm` where the host has it), whose only capability is `file` with its root at the new folder in the cache. It applies the rules of [path safety](#path-safety) and writes no file out of that folder: a path with `..`, an absolute path, and a link entry are refused by the rules, and the jail of the root folder refuses them a second time.
11. **A tool of ztcl runs no package script outside a sandbox.** When a command of the tools runs a script of a package that is not part of a run of the app, such as the tests of a dependency under `ztcl deps test`, it runs the script in an isolated thread at the level `process` by default, and `vm` where the host has it, with no capability. A capability goes to it only when the project file grants it and the user confirms the grant at the prompt of the command. A `pkgIndex.tcl` is not read at fetch time: it runs at `package require`, in the interpreter of the app, as in Tcl.

### Capabilities and approval

At `get` and `update`, after the fetch, the command prints a summary:

```text
$ ztcl get beetlebugorg/ztcl-std/http@v1.2.0
github.com/beetlebugorg/ztcl-std/http v1.2.0 (commit 6f55810eb1a1)
  provides  http::client 1.2.0
  license   BSD-2-Clause
  requires  github.com/beetlebugorg/ztcl-std/uri v1.2.0
  needs     socket channels event
The project allows: none.
Add these capabilities to allow in ztcl.project before you use the package: socket channels event
```

`ztcl deps caps` gives the same data for the whole graph. `ztcl run` and `ztcl build` fail when a required package needs a capability that `allow` does not have, so an app never loads a package that it did not approve.

What a declaration does and does not do:

- The check refuses a package that declares more than the app allows. That stops a new version that starts to need `socket` without a change to the project file.
- In one interpreter, a declaration is not a limit. A package with `allow {}` in an app with `file` can call `open`. Its procs run in the same interpreter with the same commands, and it can rename each command of the app. ztcl has no per-package limit in one interpreter, and this design adds none.
- `ztcl deps tidy` and `caps` scan the files of each package with the scanner of `--strip` and warn when the files call a command of a capability that the package does not declare. Dynamic code (`eval`, `[$cmd]`) can hide a call, so the scan is a warning and not a proof.

A real limit for each package is possible with what ztcl has, for some packages:

- **A child interpreter.** The loader makes a child with only the declared capabilities, sources the package into it, and makes an alias in the app for each exported command. This is feasible: `interp create` and aliases exist. A child with a subset of the capabilities of its parent needs a small change in `src/child.zig`, as `thread::create -caps` has for a thread. Its cost is real. Values cross as values, so `upvar`, `uplevel` into the caller, shared namespaces, TclOO classes that the app subclasses, and `snit` types do not work across it. Pure packages (an encoding, a hash, a parser) work. The child has its own compute and memory counts, inside the limits of the app.
- **A thread with `-caps`.** For a package that is a service (a client of a server, a worker), `thread::create -caps LIST` gives it its own interpreter and capabilities, and `-isolation process` gives it its own process. The app sends messages to it.

The design adds the key `isolate` of a requirement in a later stage (stage 7): `requires {github.com/x/json {v1.0.0 isolate child}}`. The app owner picks it, and `get` says when a package declares that it does not work isolated (`isolate no` in its own file).

### Run-time capabilities of a package

The run time is the run time of Tcl: `package require` sources a package into the interpreter of the app, and nothing in this design changes that. A package of Tcl or of tcllib then works as it does in tclsh: `upvar` into the caller, shared namespaces, TclOO classes that the app subclasses, and `snit` types. In one interpreter a package has the capabilities of the app ([above](#capabilities-and-approval)), and the check of rule 3 refuses a package that declares more.

An app owner who wants a tighter limit for one package asks for it in the requirement, as an option that tclsh does not have and that changes nothing for the other packages:

- `requires {github.com/x/json {v1.0.0 isolate child allow {}}}` loads the package in a child interpreter with exactly the capabilities of `allow` (a subset of the capabilities of the app, as `thread::create -caps` gives a thread), and makes an alias in the app for each exported command. A pure package (an encoding, a hash, a parser) works so. A package that needs `upvar` into the caller or shared namespaces does not, and declares `isolate no` in its own project file; `get` then refuses `isolate child` for it.
- A package that is a service can run in a thread with `-caps` and `-isolation process` or `vm`, and talk to the app by messages.

This is stage 7 of the plan.

### The tests of a hostile package

Each rule has a test with a hostile package, and the test checks that the package did nothing: no file out of its folder, no command run, no connection.

| Hostile input | The test | Stage |
|---|---|---|
| A command in the project file: `name [exec rm -rf ~]`, `allow $caps`, a line of three words | The reader gives an error, and no command runs: it has no interpreter (`src/cli/project.zig`). | 1 |
| A link entry in the archive, to a file out of the cache | The unpack refuses the archive, and no file is written out of the new folder. | 3 |
| A path with `..`, an absolute path, a reserved name | The same. | 3 |
| An archive that is not the bytes of the lock | The fetch stops before the unpack, and the cache is as before. | 3 |
| A redirect to another host, a host of the local network | The policy check refuses the connection. | 3 |
| A `pkgIndex.tcl` that calls `exec`, `file delete`, or `socket` | `get` and the fetch read it as text and run none of its commands. It runs only at `package require` in the app, as in Tcl, with the capabilities of the app. | 3 |
| A package with `allow {}` and `isolate child` that calls `open` in an app with `file` | In the child interpreter `open` does not exist. | 7 |

### Path safety

The unpack of an archive, in the own client and in the `git` fallback, refuses the whole archive when one entry breaks a rule:

- An absolute path, a drive letter, a backslash, a NUL, or an element `..` or `.`.
- A symbolic link or a hard link. The zip reader reads the Unix mode of each entry and refuses a link. No entry of the cache is a link.
- Two paths that are equal with no case, or equal after Unicode normalization, so a checkout on macOS and Windows has the same files as on Linux.
- An element with a name that Windows reserves (`CON`, `NUL`, `COM1`, and the others), or that ends in a dot or a space.
- Limits: 64 MiB for the archive, 256 MiB unpacked, 16 MiB for one file, 20,000 entries, 255 bytes for a path, and a ratio of 200 between the unpacked size and the compressed size of an entry. The inflate writes into a buffer of the declared size and stops at its end.

The files go into a new folder with mode 0444, and their folders 0555. The executable bit of an entry is dropped.

### Names, typosquatting, and confusion

- A path has its owner, so `beetlebugorg/ztcl-std/base64` and `beetlebogorg/ztcl-std/base64` are different paths. `get` warns when a new path is at a distance of one or two edits from a path that the lock or the cache has, and when a new repo has the same name as a locked repo with another owner.
- The short form is only for GitHub, and it has one meaning.
- The prefixes `ztcl::`, `ztk::`, `tcl::`, `Tcl`, `Tk`, and `TclOO` are reserved for `provides`. A built-in name always has precedence, so a package cannot replace `ztcl::json`.
- Two packages that provide one classic name are an error.
- The `path` key of a package must match its location, so a copy cannot claim the path of its origin.

### A mirror or a checksum database

Go has `sum.golang.org`, a public log of the hash of each version. It finds a host that gives other bytes to other users, and a tag that changed before a project locked it. Without it, the first fetch of a version is trust on first use: the lock then protects each later build, and a moved tag is an error.

The design starts with no database, for these reasons. It needs a server that the project runs and pays for, with a signed log and its keys. The user base is small, so few users see each version first. The lock has the form of Go's hash, so a later database can use the same lines. `ztcl deps verify --refetch` compares the cache with a new download, from another network if the user wants. [Open question 3](#8-open-questions) has the choice.

### Reproducible builds

The same project file, lock, and source give the same bytes from `ztcl build`, as today. The payload has the folders of the lock in sorted order and fixed file times. `ztcl deps verify` checks the inputs. A pseudo-version and a commit in the lock fix the code of an untagged dependency.

### What is not solved

- Trust on first use, without a checksum database.
- A bad release by the real owner. `update` gets it. The capability summary shows a new capability and not new code in an existing capability. Review of the code is the job of the user.
- A per-package limit inside one interpreter. A package that loads as in Tcl has each capability of the app; `isolate child` is the choice of the app owner.
- A compromised GitHub account with the same owner name.
- `git` in the fallback is a program outside the sandbox, with its own bugs.
- Revocation: no list of bad versions. A user learns of one from the owner.
- The name lookup and TLS of the fetch trust the system resolver and the system roots.

## 6. The standard library repo

### Name and scope

The proposed name is `beetlebugorg/ztcl-std`. The name shows that it is the library of ztcl and is apart from tcllib. The name `beetlebugorg/tcllib` looks like a copy of the tcllib project, and users can take it for the real one. The user's example `beetlebugorg/tcldims` is a repo of its own and works the same way.

Scope: Tcl-only packages that run on ztcl with no capability or with a declared capability, each in a folder with its project file, its tests, and its reference page. First the packages that users need most and that the built-in modules of ztcl do not have: `cmdline`, `csv`, `struct::list`, `struct::set`, `textutil`, `fileutil`, `uri`, `base32`, `md5`, `sha1`, `sha256`, `yaml`, `markdown`, `logger`, `snit`. `json` and `http` stay built-in modules of ztcl. One tag for the repo, one CI that runs each folder's tests with `ztcl test` on each target, and one `LICENSE` per license in the repo.

### The license of tcllib

These are the facts from the tcllib 2.0 tree of the batteries work (`license.terms` and the headers of the files):

- `license.terms` is the license of Tcl: "permission to use, copy, modify, distribute, and license this software and its documentation for any purpose, provided that existing copyright notices are retained in all copies and that this notice is included verbatim in any distributions." Modifications can have other terms if the first page of each changed file says so. The SPDX identifier is `TCL`. It is a permissive license with no copyleft.
- The terms apply "unless explicitly disclaimed in individual files". Some files have other notices: five files are public domain, and `snit`, `textutil/expander.tcl`, and `struct/skiplist.tcl` refer to their own `license.txt`.
- `math/filtergen.tcl` has a GPL-3.0-or-later notice of a JavaScript source that it is derived from. That file cannot go into the repo under the terms of tcllib.
- The copyright holders are Ajuba Solutions and other parties, with many contributors.

Rule 7 of AGENTS.md is about the code of ztcl: "Copy no code from Tcl or from a project with a copyleft license." tcllib is a separate project from Tcl, with the same license text. A separate repo that has tcllib modules under their own license, with their notices, is a different thing from code in ztcl. The license allows it. The user decides if the project does it.

| Option | Cost | Gain |
|---|---|---|
| A. Carry tcllib modules as they are, with `license.terms`, the notices, and a credit page | Low: a project file and a test run for each module, a review of each file's header, and the exclusion of each file with another license (such as `math/filtergen.tcl`). Updates follow tcllib releases. Bugs that come from ztcl's differences need a fix in ztcl or a patch file with its own note. | Hundreds of modules at once, with the API that Tcl users know. |
| B. Write our own modules | High: each module from its manual page, with new tests, as `src/lib/http.tcl` was. | One license for the whole repo, our style, and code that uses ztcl's built-in modules. |
| C. A mix | Medium: carry the large stable modules (`snit`, `struct`, `textutil`, `yaml`, `markdown`), write our own where a built-in module of ztcl does it better (`json` and `sha256` on native code), or where the tcllib module needs a capability that ztcl does not want to give. | The breadth of A with the control of B where it counts. |

The recommendation is C, with A as the first step for the modules that run today. Each module of tcllib stays in its own folder with `license {TCL license.terms}` and its own notices, and the repo README says that the modules come from tcllib.

### What runs on ztcl today

The run: the `ztcl` program of `zig build` on `main`, with `--allow package,file,channels,clock` and then also `interp`, and `lappend auto_path` of the tcllib 2.0 `modules/` folder. One `package require` and one call of each module:

| Module | Version | With `package,file,channels,clock` | With `interp` too |
|---|---|---|---|
| base64 | 2.6.1 | ok | ok |
| md5 | 2.0.9 | ok | ok |
| sha1 | 2.0.5 | ok | ok |
| sha256 | 1.0.6 | "invalid command name interp" | ok |
| struct::list | 1.9 | "invalid command name interp" | ok |
| struct::set | 2.2.5 | ok | ok |
| struct::matrix | 2.2 | "invalid command name interp" | ok |
| struct::graph | 2.4.4 | "invalid command name interp" | ok |
| textutil::string | 0.9 | ok | ok |
| csv | 0.10 | ok | ok |
| cmdline | 1.5.3 | ok | ok |
| snit | 2.3.4 | "invalid command name interp" | ok |
| uri | 1.2.8 | ok | ok |
| json, json::write | 1.3.6, 1.0.5 | ok | ok |
| math::statistics | 1.6.1 | "invalid command name interp" | ok |
| fileutil | 1.16.3 | ok | ok |
| yaml | 0.4.2 | ok | ok |
| Markdown | 1.2.4 | ok | ok |
| logger | 0.9.5 | "invalid command name interp" | ok |
| term::ansi::code::ctrl | 0.4 | ok | ok |
| uuid | 1.0.9 | "invalid command name pid" | "invalid command name pid" |

21 of 22 modules run with `interp` on. The modules that fail without it use `interp alias {} NAME {} TARGET`, an alias in the same interpreter. That alias reaches no host resource and no child, but it is part of the capability `interp` today. `uuid` calls `pid`, a command of the capability `exec`. [Open question 5](#8-open-questions) has the choice for `interp alias`.

## 7. How it fits what exists

- **Built-in modules.** A built-in name has precedence over a dependency. A dependency can require a built-in module with `package require ztcl::json` and needs no entry in `requires`. `ztcl build --strip` keeps the modules that the dependencies require, from the same scan.
- **`ztcl build`.** With no script argument and a `ztcl.project` in the current folder, it reads `main`, `files`, `data`, `allow`, `net`, `tcl`, and the dependencies. The flags of today stay, and a script argument keeps the behavior of today.
- **`ztk bundle`.** It reads the same file, as the native UI design said for `ztk.app`. The targets of the file give `--target` with no flag, and `ztk bundle --all` makes each target that the host can make.
- **The wasm builds.** `ztcl build --wasm` and `--component` put the dependencies into the payload as above. A web page that loads `ztcl.wasm` through `web/ztcl.mjs` with no build gets the dependencies from the page: `ztcl build --wasm` writes them, or the page mounts a zip with `ztcl.vfs.mountBytes`. A wasm build never fetches.
- **Phones.** The code of a dependency is in the app at build time. The app downloads no code. That fits the rule of the App Store against code downloaded at run time (guideline 2.5.2), and the same rule of Google Play.
- **libztcl and Zig embedders.** The project file reader and the dependency table are Zig APIs (`ztcl.project.read`, `Interp.deps`). An embedder can give a table of its own. The fetch is not part of the library.

### Docs

| Page | Content |
|---|---|
| `docs/projects.md` | `init`, the rules of a good project, the project file and its keys, `ztcl run`, and `ztcl test`. |
| `docs/packages.md` | Dependencies: the paths, the versions, the commands, the lock, vendor, offline work, private repos, and a worked example. |
| `docs/package-security.md` | The rules of section 5, for users and package authors. |
| `docs/build.md` | A section "From a project file". |
| `docs/limits.md` | The capabilities of a dependency. |
| `docs/references/packages.md` | Credit to Go's module design (paths, minimal version selection, the `h1:` hash form, pseudo-versions). No code of Go is used. |
| ztk `docs/cli.md`, `docs/projects.md` | `ztk init`, `ztk run`, and `ztk bundle` with the project file. |

`tools/build-docs.py` lists the three new pages.

### The worked example

```sh
$ ztk init --platforms ios,macos foobar
foobar/ztcl.project
foobar/main.tcl
...
Next: cd foobar && ztk test && ztk run
$ cd foobar
$ ztk get beetlebugorg/ztcl-std/csv
github.com/beetlebugorg/ztcl-std/csv v1.0.0 (commit 0c1f2e8d77a1)
  provides  csv 0.10
  license   TCL
  needs     (no capability)
$ cat >> lib/model.tcl <<'EOF'
package require csv
proc model::import {text} {
    foreach line [split $text \n] {model::add [lindex [csv::split $line] 0]}
}
EOF
$ ztk test
tests/model.test: 3 passed
tests/ui-tk.test: 1 passed
$ ztk bundle --target aarch64-macos -o build/Foobar.app
$ ztk bundle --target aarch64-ios-simulator -o build/Foobar.app
$ git add . && git commit -m "Start Foobar"
```

The commit has `ztcl.project` with `requires {github.com/beetlebugorg/ztcl-std/csv v1.0.0}` and `ztcl.lock` with one line. A clone on another computer runs `ztk deps download` once, or uses `vendor/`, and builds the same bytes.

### The staged plan

1. **The project file, `ztcl init`, `ztcl run`, and `ztcl test`.** The reader of `ztcl.project` (Zig, with the tests of each error), the templates `tool` and `library`, `ztcl test` with `tools/suite/tcltest.tcl` as a built-in `tcltest` module, and `zig build test-init`. This is the smallest useful step: a user gets a project that runs and tests in one command, with no network code.
2. **Local dependencies.** `requires` with `replace` and `vendor/`, the dependency table in `package require`, the read-only mounts, the capability check, the hash, and `ztcl build` from a project file.
3. **The fetch.** The refs over HTTPS with the allowlist of hosts, the archive download over the own TLS client, the SHA-256 check before the unpack, the unpack in an isolated thread with path safety, the cache, the lock, minimal version selection, and `get`, `tidy`, `download`, `vendor`, `update`, `verify`, `list`, `why`, and `caps`. First GitHub only. The fix of the name lookup of the runner, if stage 3 finds a bug.
4. **ztk.** `ztk init` with the templates `app` and `ui-library`, `ztk run`, `ztk test`, and `ztk bundle` from `ztcl.project`, in ztk after work item 9. A PR to the native UI design renames `ztk.app` and `ztk new`.
5. **The standard library repo.** After the user's decision on tcllib: the first 15 packages, with CI on each target.
6. **More hosts and private repos.** GitLab and Codeberg archives, the `git` fallback, the credentials, and `HTTPS_PROXY`.
7. **Isolation for each package, by choice.** `isolate child` of a requirement, with its `allow`, and the thread form of a package that is a service, with `-isolation vm` where the host has it. The default stays the load of Tcl.
8. **A checksum database**, if the user approves it.

## 8. Open questions

1. **The file name.** `ztcl.project` (recommended), or `ztk.app` for apps and another name for the rest. Recommendation: `ztcl.project` for each kind, and a ztk PR that changes the native UI design.
2. **The default platforms of `ztk init`.** `macos,windows,linux` (recommended: each host can bundle them and the tests run in CI), or `all`. Recommendation: the three desktops, and `--platforms all` for phones and the web.
3. **A checksum database.** None at first (recommended), a log run by the project, or a mirror. Recommendation: none until users ask for it. The lock format allows one later.
4. **The capabilities of tests.** Tests run with no capability (recommended, rule 2 of a good project), or with `allow` of the project. Recommendation: none, with a key `test-allow` for tests that need a capability. Decided (ztcl#1371): none by default, and the key `test_allow` and `ztcl test --allow LIST` for tests that need a capability. The key has an underscore, as `read_only` and `exec_env` have.
5. **`interp alias` in the same interpreter.** Seven of the tested tcllib modules need it, and today it needs the capability `interp`. Recommendation: allow `interp alias {} NAME {} TARGET` with no capability, as a separate ztcl issue, because it reaches no host resource and no child.
6. **An update of a project to a new template.** No command (recommended), or `ztcl init --upgrade` that writes only the files that do not exist. Recommendation: no command. The `made-by` key allows a later one.
7. **tcllib in `ztcl-std`.** Options A, B, or C of [section 6](#the-license-of-tcllib). Recommendation: C, with the modules that run today carried as they are, under their license.
8. **The repo name.** `beetlebugorg/ztcl-std` (recommended) or another name.
9. **The command names.** `ztcl get` and `ztcl deps ...` (recommended), or all commands at the top level as in `go`. Recommendation: `get` at the top level because it is the common one, and the rest under `deps`, so the top level of `ztcl` stays short.
