# Build a program

`ztcl build` writes one native binary from a Tcl program. The binary has the scripts and the files of the program in it, and it runs with no ztcl install and no script files on disk. One host builds the binary of each target, with no Zig toolchain.

The binary has the interpreter, and the JIT where the target has one. With `--aot`, it also has the machine code of its procs, compiled at build time ([Compiled code](#compiled-code)).

## A first program

`main.tcl`:

```tcl
puts "hello, $argv"
source [file join [file dirname [info script]] greet.tcl]
puts [greet [lindex $argv 0]]
```

`greet.tcl`:

```tcl
proc greet {who} {
    set f [open //zipfs:/app/data/greeting.txt]
    set text [string trim [read $f]]
    close $f
    return "$text, $who"
}
```

`data/greeting.txt` has the line `Good morning`.

```console
$ ztcl build -o hello --embed greet.tcl --embed data main.tcl
hello: 1981951 bytes (x86_64-linux runtime: 1981240 bytes, payload: 703 bytes)
$ ./hello world
hello, world
Good morning, world
```

The scripts on the command line run in order, as `ztcl --scripts a.tcl b.tcl` runs them. Each file of `--embed`, and each script, is a read-only file under `//zipfs:/app/`, with its path as given. A folder adds each file below it. So `info script` in `main.tcl` is `//zipfs:/app/main.tcl`, and `source` of a path next to it reads the embedded file. The words after the program name are `$argv`, and the binary reads no option of its own.

## Other targets

`--target` gives the binary of another platform:

```console
$ ztcl build --target aarch64-linux -o hello-arm64 --embed greet.tcl --embed data main.tcl
hello-arm64: 1559823 bytes (aarch64-linux runtime: 1559112 bytes, payload: 703 bytes)
$ ztcl build --target aarch64-macos -o hello-mac --embed greet.tcl --embed data main.tcl
hello-mac: 1751350 bytes (aarch64-macos runtime: 1740472 bytes, payload: 703 bytes)
$ ztcl build --target x86_64-windows -o hello.exe --embed greet.tcl --embed data main.tcl
hello.exe: 2106047 bytes (x86_64-windows runtime: 2105344 bytes, payload: 703 bytes)
```

The targets are `x86_64-linux`, `aarch64-linux`, `x86_64-macos`, `aarch64-macos`, `x86_64-windows`, and `aarch64-windows`. The default is the host. [Targets](targets.md) lists the features, the limits, and the CI checks of each target.

Each target has a prebuilt runtime binary. `ztcl build` copies it, adds the payload (a zip archive of the scripts and the files), and writes the offset of the payload into the copy. It looks for the runtime of a target in this order:

1. The file of `--runtime FILE`.
2. `T/ztcl` (or `T/ztcl.exe`) in the folder of the environment variable `ZTCL_RUNTIME_DIR`.
3. `../lib/ztcl/runtime/T/` next to the folder of the `ztcl` program.
4. For the host target, the `ztcl` program itself.
5. The cache of the user, where `ztcl runtime install T` puts it. When it is not there, `ztcl build` asks before it downloads it from the release of the same version, and downloads with no question with `--yes` or `ZTCL_RUNTIME_DOWNLOAD=1` ([Runtimes](sdks.md#runtimes)).

A build from source makes the runtimes with `zig build runtimes`, into `zig-out/lib/ztcl/runtime/`.

The Linux programs of a release have no debug data, and neither have the runtimes of `zig build runtimes`. The program of `ztcl build` has the size of its runtime and the scripts: from the `ztcl` program of a release, about 18 MB on x86-64 and 15 MB on arm64. A `ztcl` program that you build from source has DWARF sections (`.debug_*`), which the loader does not read, and `ztcl build` leaves them out of its copy.

The same input and target give the same bytes on each build.

## macOS and Windows

A binary for macOS has an ad hoc code signature, which `ztcl build` writes on each host. arm64 macOS runs it with no other step. With `vm` in `--allow`, the signature has the entitlement `com.apple.security.virtualization`, which `ztcl::vm` needs. A Developer ID signature needs it too: pass `--entitlements tools/vm-guest/vz.entitlements` to `codesign`. A binary for other users needs a Developer ID signature and notarization. These are the usual commands on a Mac, after the build. The CI of ztcl does not run them:

```sh
codesign --force --options runtime --sign "Developer ID Application: NAME" hello-mac
xcrun notarytool submit hello-mac.zip --keychain-profile PROFILE --wait
```

The JIT needs writable and executable memory (`MAP_JIT`). The ad hoc signature of `ztcl build` has the entitlement `com.apple.security.cs.allow-jit`, and so does the `ztcl` of `zig build`. A signature of your own with the hardened runtime (`--options runtime`) needs it too: pass it in the file of `--entitlements`. Without it the JIT gets no memory, and the scripts run in the interpreter with no error.

A binary for Windows has no signature. Sign it after the build with `signtool` or `osslsigncode`.

## Capabilities

A built program has the sandbox of the interpreter. By default it has the clock and the event loop, reads its own files under `//zipfs:/app/`, and has no other access to the host:

<!-- console -->
```console
$ cat look.tcl
puts [file exists look.tcl]
$ ztcl build -o look look.tcl
...
$ ./look
could not read "look.tcl": permission denied
  a file outside the program needs the capability file: build the program with --allow file
$ ztcl build --allow file -o look look.tcl
...
$ ./look
1
```

| Option | Description |
|---|---|
| `--allow LIST` | The capabilities of the program, with the names of `ztcl --allow` (see [Limits and capabilities](limits.md)). `embedded` is always on. |
| `--read-only A,B` | The host folders that `file` and channels read at run time, and nothing else: each write and each other path gives "permission denied" ([Limits](limits.md#read-only-folders)). Linux and macOS. |
| `--root PATH` | The root folder of `file` and channels at run time, a jail that `..` and symlinks cannot leave. Without it, a program with `file` or `channels` uses the real paths of the host, as the `ztcl` program does. |
| `--threads N` and the other limit flags of threads | The limits of the threads of the program, with the meaning of the flags of `ztcl` (see [Threads](threads.md)). They go into the manifest as one `limits` line, and the program starts with them. |
| `--no-jit` | Turns the JIT off. The JIT is on by default on a target with a JIT. |
| `--aot` | Compiles the procs to machine code in the runtime, with the JIT off for the rest (see [Compiled code](#compiled-code)). |
| `--compress` | Stores each file with deflate when that is smaller. The default stores each file as it is. |

## A smaller binary

`--strip` builds a runtime with only the parts that the scripts use: the command groups, the capabilities of `--allow`, the modules of `package require`, and the JIT. With 1.0.0-beta.26, a hello world is 6,564,721 bytes on x86-64 Linux, and 19,392,785 bytes with the full runtime. The strip mode needs the source of ztcl and Zig. [Strip a program](strip.md) has the rules, the report, `--check`, and `--profile`.

## The edge runtime

`zig build edge-runtimes` builds small runtimes for programs that answer requests. It needs the source of ztcl and Zig. The runtimes go in `zig-out/lib/ztcl/runtime-edge/`, one folder for each target, and the build prints the size of each one. The Linux archives of a release have the same folder `runtime-edge`.

| Target | Runtime |
|---|---|
| `x86_64-linux` | 2,951,752 bytes |
| `aarch64-linux` | 2,437,392 bytes |
| `wasm32-wasi` | 2,387,347 bytes |

`ztcl build` uses them with `ZTCL_RUNTIME_DIR` or `--runtime`:

```console
$ zig build edge-runtimes
$ ZTCL_RUNTIME_DIR=zig-out/lib/ztcl/runtime-edge ztcl build -o hello --embed greet.tcl --embed data main.tcl
```

`ztcl build` puts no scripts into the runtime of `wasm32-wasi`.

| Has | Has not |
|---|---|
| The Tcl language, with `regexp`, `binary`, and `zlib` | The JIT, TclOO, and coroutines |
| `ztcl::json` and `ztcl::tls` | The other modules |
| The capabilities `clock`, `event`, `socket`, `file`, `channels`, `env`, and `package`, each off until `--allow` names it | `interp`, threads, `exec`, `ztcl::vm`, and the capabilities of a desktop or a device |
| The time zones of the system | The time zones and the encoding tables that the full runtime has in it |

A call of a command that is not in the runtime gives an error that names its feature ([Strip a program](strip.md#the-error-of-a-stripped-command)).

`-Dprofile=edge` gives one build these parts: `zig build -Dprofile=edge` installs the runtime as `zig-out/bin/ztcl`. A flag on the command line wins over the profile. `-Dmod-text=true` adds the module `ztcl::text`, `-Djit=true` adds the JIT, `-Dtzdata=true` adds the time zones, and `-Denc-tables=true` adds the encoding tables. `-Ddrop=LIST` replaces the list of the features that the profile leaves out. The profile cannot have `-Dcext` or `-Daot-region`.

## Compiled code

`--aot` compiles the procs of the program to machine code at build time. The code goes into the code region of the runtime, a part of its text segment, so the program needs no executable memory at run time: it has no page that is writable and executable, and on macOS no `MAP_JIT`, until it loads a WebAssembly module: the engine of `ztcl::wasm` reserves its region for JIT code with the first module, and not at the start of the program. The runtime must be a build of `zig build -Daot-region` for the CPU and the system of the computer that runs `ztcl build`. The `ztcl` of such a build is its own runtime:

`fib.tcl`:

<!-- run -->
```tcl
proc fib {n} {
    if {$n < 2} { return $n }
    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
}
puts [fib 30]
```

```console
$ zig build -Doptimize=ReleaseSafe -Daot-region
$ zig-out/bin/ztcl build --aot -o fib fib.tcl
fib: 9190898 bytes (aarch64-macos runtime: 9190194 bytes, payload: 790 bytes)
aot: 1 of 1 procs, 2520 of 1048512 bytes of the code region
$ ./fib
832040
```

On an arm64 Mac, this program ran in 79 ms, as with the JIT, and in 117 ms with `--no-jit`.

The build compiles each `proc` command at the top level of a script, or of an embedded file with the extension `.tcl`, when each word of the command is literal. It makes the code of tier 1 of the JIT for the body. Each other part of the program runs in the interpreter, and the JIT is off for it. A proc that the program defines again with another body runs in the interpreter, because the runtime gives a proc its compiled code only when the hash of its bytecode is the hash of the build. When the runtime has another layout of its values than the runtime of the build, it uses no compiled code, and the program gives the same output with the interpreter. A program that needs more code than the region holds is an error of the build. With the environment variable `ZTCL_JIT_STATS=1`, the program writes the counts of the JIT at exit, and `aot=N` is the count of the compiled procs that ran.

`-Daot-region` builds for macOS on arm64, and for Linux on x86-64 and arm64. On another target it is an error of the build, and `--aot` needs a runtime with the region. The output of `--aot` on this page is from arm64 macOS.

## The files of a program

The files of the mount `//zipfs:/app/` do not change on the disk. `open` for reading, `source`, `glob`, and the queries of `file` (`exists`, `isfile`, `isdirectory`, `size`, `type`, `mtime`, `stat`, `readable`, `normalize`) work on it. `file copy` copies a file or a folder of the mount to the disk, with the `file` capability. `open` of a file of the mount to write keeps the new data in memory while the program runs. A new file is an error:

```console
$ cat ls.tcl
puts [glob -directory //zipfs:/app -tails *]
puts [file size //zipfs:/app/data/greeting.txt]
puts [catch {open //zipfs:/app/new.txt w} msg]
puts $msg
$ ztcl build -o ls --embed data ls.tcl
$ ./ls
data ls.tcl
13
1
file "//zipfs:/app/new.txt" not created: operation not supported
```

## Zip files at run time

The `zipfs` command mounts a zip file under `//zipfs:/`, as in Tcl 9. A mount of a file needs the `file` capability, and the zip file is a file inside the root folder:

```console
$ cat mount.tcl
zipfs mount lib.zip lib
source //zipfs:/lib/hi.tcl
puts [zipfs list]
$ ztcl --allow channels,file --root . mount.tcl
from the zip
//zipfs:/lib/hi.tcl
```

| Command | Description |
|---|---|
| `zipfs mount ?ZIPFILE? ?MOUNTPOINT?` | Mounts a zip file. With one word, gives the zip file of a mount point. With none, gives the mounts. |
| `zipfs unmount MOUNTPOINT` | Removes a mount. The mount of a built program stays. |
| `zipfs list ?-glob? ?PATTERN?` | Gives the path of each file of each mount. |
| `zipfs info FILE` | Gives the zip file, the size, the compressed size, and the offset of a file. |
| `zipfs exists FILE` | Gives 1 for a file or a folder of a mount. |
| `zipfs root` | Gives `//zipfs:/`. |

The reader reads stored and deflate entries, zip64 sizes, and a zip archive after other bytes. An entry is decompressed into the memory of the interpreter, so the memory limit stops a zip bomb.

An embedder turns on the mounts with the capability `embedded` (reads of the mounts only) or `file`, and mounts its own memory with `ztcl.vfs.mountBytes`. See [Embed in Zig](embedding.md).
