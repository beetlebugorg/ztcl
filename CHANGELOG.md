# Changelog

## Unreleased

- **The documentation, the book, and the website use CC BY-NC-SA 4.0** (`LICENSE-docs`): no commercial use, such as a printed copy for sale. The code, and each code example of the documentation, stay BSD-2-Clause.
- **`ztcl::typeset` sets Markdown tables** (ztcl#1562): pipe tables with the alignment of each column, a column width from the widest cell, narrower columns when the table does not fit, a page break between rows but not after the header row, and rules above and below the header row and below the last row.
- **`ztcl::typeset book` makes a table of contents** (ztcl#1562): the style key `toc` gives its depth, and `toc_title` its title. Each entry has the number, the folio, and a link to its place, and the pages of the contents have roman folios.

## v1.0.0-beta.10 (2026-12-05)

`interp.call` from JavaScript, `ztcl::appdata`, `ztcl::file sync`, `ztcl::sysinfo`, read-only host folders, `package require tls`, a DNS cache and the resolv.conf options, and the results of tclsh for `binary`, `file`, and integer errors

- **The benchmark tools compare more than one release of Tcl** (ztcl#1546): `tools/bench-site.py`, `tools/bench.py`, `bench/compare/run.py`, and `bench/compare/quiet-run.sh` take `--tclsh NAME=PATH` more than once, and `tools/kostya.sh` takes `-t NAME=PATH` more than once. Each tclsh gets a column, and in `bench/compare` a bar in each chart and the language `tclshNAME`. The newest tclsh is the baseline of the summary. `--tcl-deps NAME=DIR` gives each release its own tcllib and tcltls. The workflow `bench.yml` builds tclsh 8.6.16, 9.0.5, and 9.1.0 with their Thread package and measures each one. `tools/kostya.sh` lets the `package require Tcl 8.6` of the programs pass in Tcl 9, and `tools/bench.py` leaves out the thread scripts, which need capabilities.
- **`interp.call` and `interp.tcl` call a Tcl command from JavaScript with each argument as one word** (ztcl#1516): no script text to quote, so a value with spaces, braces, `[`, or `$` reaches the command as data. `interp.tcl.NAME.SUB(...)` calls a subcommand, a worker has `worker.call` and `worker.tcl`, and an error is a `TclError` with the error code.
- **`ztcl::appdata NAME`** gives the data folder of an app (ztcl#1384), behind the capability `file`: `$XDG_DATA_HOME/NAME` or `~/.local/share/NAME` on Linux, `~/Library/Application Support/NAME` on macOS, and `%APPDATA%\NAME` on Windows. In a root folder it gives `/.local/share/NAME`. It makes no folder.
- **`ztcl::file sync`** writes a file channel to the disk (ztcl#1313): fsync on Linux, `F_FULLFSYNC` on macOS, `FlushFileBuffers` on Windows, and `fd_sync` on WASI preview 1. `ztcl::file sync -dir PATH` syncs a folder after a rename. It is part of the capability `file`.
- **`file tail`, `dirname`, and `split` read the paths of Windows on a Windows host** (ztcl#1439): `\` is a separator and a drive is a volume, as in tclsh, so `C:\a` splits as `C:/ a`. Other systems keep their behavior.
- **Procs, namespaces, and variables act as in tclsh 8.6 and 9.1** (ztcl#977):
  - `proc` and `coroutine` give the error `can't create procedure "NAME": unknown namespace` for a name in a namespace that does not exist, and a proc that `rename` moves runs in its new namespace.
  - `return` keeps an option of its own, such as `-foo`, in the options of `catch`, also with `-level 0` and at the end of a proc. `-options` with a value that is not a dictionary is an error.
  - `namespace delete` checks each name before it deletes a namespace. `namespace upvar` and `namespace children` give an error for a namespace that does not exist.
  - The ensemble option `-namespace` is read-only, and `create` does not take it. A target of `-map` with no `::` gets the namespace of the call of `create` or `configure`.
  - `global`, `variable`, `upvar`, and `namespace upvar` give an error for a local name of the form `name(key)`, and `global` for a namespace that does not exist. `variable` with no argument does nothing.
  - `trace vinfo` lists the traces of `trace add variable` too, and `trace vdelete` removes them. `tcl::unsupported::inject` gives the result of the injected command to `yield`, as in Tcl 8.6.
  - `namespace import ::NAME` imports from the global namespace.
  - The errors of `unset`, `upvar`, `rename`, `namespace`, and the ensemble options have the codes of Tcl, such as `TCL LOOKUP VARNAME`, `TCL LOOKUP LEVEL`, and `TCL OPERATION RENAME TARGET_EXISTS`. `unset` of a missing element gives `no such element in array`.
- **`file normalize` resolves the symbolic links in the middle of a path,** as tclsh does (ztcl#1322): with `link` a link to `real`, `file normalize link/sub` gives `.../real/sub`. A link at the last name stays, a `..` after a link goes up from its target, and a missing name or a loop of links keeps the rest as text. In the root folder no link is followed, as before.
- **`binary` and the word commands give the results of tclsh 8.6 and 9.1** (ztcl#979): `binary decode uuencode` reads its text as Tcl does, also text that is not whole lines, with the errors `invalid uuencode character` and `short uuencode data`. `wu`, `Wu`, and `mu` read an unsigned value. `binary format w` of a value above 64 bits gives an overflow error in Tcl 8.6 and keeps the low bits in Tcl 9.1. `x*` in `binary format` is an error. The errors of `binary` have the codes of Tcl (`TCL BINARY DECODE INVALID`, `TCL WRONGARGS`, `TCL BINARY ENCODE LINE_LENGTH`), and in Tcl 9.1 a bad character shows its number, such as `(U+00007A)`. `expected floating-point number` has the code `TCL VALUE NUMBER`. `tcl_endOfWord` and the other word commands read `tcl_wordchars` and `tcl_nonwordchars`, and give -1 for a word with no separator after it, as tclsh does.
- **Fixes:** a new thread gets the zip mounts of its creator, so a thread of a bundled app reads the files of the app (`//zipfs:/app/`). A mount of the embedder shares its bytes, and a mount of a file of `zipfs mount` gives the thread a copy (#1480).
- **`package require tls`:** the commands of the C extension tcltls (`tls::socket`, `tls::import`, `tls::status`, `tls::init`, and the others) over `ztcl::tls`, for scripts such as tkchat and the users of tcllib (ztcl#1491). `ztcl::tls import` starts TLS on an open socket (STARTTLS), and `ztcl::tls status` gives the suite and the certificate of the server. The package checks the certificate by default; an option that needs TLS 1.2 or older, an OpenSSL cipher list, a client certificate, or a server is an error.
- **`Interp.cInt` for embedders:** the integer of an argument as `Tcl_GetIntFromObj` gives it, with the error codes of the Tcl release in use: `TCL VALUE INTEGER` for each value that is no integer in Tcl 8.6, the codes of `Interp.int` in Tcl 9.1, and `ARITH IOVERFLOW` outside 32 bits. ztk can read the integer options of a widget with it in place of its own fix.
- **The commands of Tcl with subcommands are ensembles** (ztcl#1492): `dict`, `string`, `info`, `array`, `binary`, `chan`, `clock`, `encoding`, `file`, `namespace`, `tcl::prefix`, and in Tcl 9.1 `zipfs`. `namespace ensemble exists` gives 1 for them, `namespace ensemble configure` gives the map of tclsh 8.6.16 or 9.1 (such as `get ::tcl::dict::get`), and each target, such as `::tcl::dict::get` or `::tcl::binary::encode::base64`, is a command. A script can change the map: tkchat adds `dict getwithdefault`. A run that does not use them makes none of the target commands, and the bytecode inlines `dict get` and the others as before. After a change of one of these ensembles, the bytecode takes the slow path. A bad option of `namespace ensemble configure` has the option in its error code, as in Tcl.
- **`ztcl run` applies the key `net` of a project** (ztcl#1495): the program gets the network policy of `net`. A policy other than `loopback` gets a line in the question of the run, and "always" stores it for the folder and the code of the project. `ztcl run --net POLICY` gives the same policy in advance; with no terminal, a run without it stops with status 2. The question and its store are in the new module `consent` of the library, so `ztk run` asks the same question and offers "always".
- **The error codes of Tcl 8.6 for integer arguments:** in Tcl 8.6 mode, the commands that Tcl reads with `Tcl_GetIntFromObj` give `TCL VALUE INTEGER` for an argument that is no integer, and `ARITH IOVERFLOW` for a big integer, as Tcl 8.6 does: `string repeat`, `lrepeat`, `lsort -stride`, `string compare -length`, `string equal -length`, `binary` counts, `info level`, `info frame`, the widths of `format`, `time`, `open` permissions, `interp recursionlimit`, and `interp limit`. `read` with a bad count gives `TCL VALUE NUMBER`, as Tcl does in each release.
- **`fileevent` and `chan event` take a unique prefix of the event name,** as in Tcl: `fileevent $f read` was an error (io-53.4).
- **`exec` on Windows gives a program the standard handles and sockets of `>@`, `2>@`, and `<@`.** `>@stdout` and `2>@stderr` gave "invalid argument", since the descriptors 1 and 2 of the standard channels went to `CreateProcessW` as handles, and `<@$sock` gave the descriptor in place of the SOCKET.
- **`exec` on Windows adds `SYSTEMROOT` to the environment of a program when the list of `--exec-env` has none,** as Go does: without it Winsock of the program can not open a socket.
- **tools/suite.sh runs the child `tclsh` of the tests on Windows:** `/ztclsh` is a copy of the runner with its options in a file (`ZTCL_SUITE_ARGS`), and `exec` gets a folder for its temporary files. Git Bash no longer turns `/ztclsh` into a path below its own folder. Of the tests that pass on Linux, 20 fail on Windows, down from 82.
- **The error codes of the getters of the C API:** `Tcl_GetIntFromObj` gives `TCL VALUE INTEGER` for a value that is no integer, `Tcl_GetWideIntFromObj` and `Tcl_GetLongFromObj` give `TCL VALUE NUMBER` for text and `TCL VALUE INTEGER` for a double, and each gives `ARITH IOVERFLOW` for an integer too large for its type, as Tcl 8.6 does. `Tcl_GetDoubleFromObj` and `Tcl_GetBooleanFromObj` give `TCL VALUE NUMBER`. Before, a C package saw no error code.
- **`ztcl::sysinfo signal` and `nice`** send a signal to a process and change its priority, behind the new capability `signal`, off by default and apart from `sysinfo` (ztcl#1418). They use kill(2) and setpriority(2) on Linux and macOS, and TerminateProcess and SetPriorityClass on Windows. A script no longer needs `exec kill` to end a process.
- **Read-only folders for `file` and the channels:** `--read-only /proc,/sys` gives a script those host folders for reading only, at their host paths. A write, a delete, a path outside the list, and a link out of a folder give "permission denied". On Linux the kernel checks each open beneath its folder, so `/proc/self/root` cannot reach the rest of the host (ztcl#1419). An embedder calls `fsroot.setReadOnly`.
- **Less native stack for each Tcl level in the bytecode loop:** 18 rare operations (such as `lset`, `lassign`, `dict exists`, and `string index`) and the slow paths of the common ones run out of line, so their temporaries no longer take room in the frame of the loop. On Linux x86_64 with no JIT, the frame goes from 4.6 KB to 3.2 KB, and a recursion through `catch` reaches depth 501 in place of 394 before the limit of the native stack (ztcl#1276).
- **The DNS client keeps its answers** for the TTL of their records, at most 1 hour, and a missing name for 10 s: at most 64 names for each root interpreter (ztcl#1279). The policy check runs on each use.
- **`socket -async` no longer blocks during the DNS lookup** on Linux, macOS, and iOS: the lookup runs on a helper thread, the call returns the channel at once, and a failed lookup is the error of the channel (ztcl#1279). The checks of the network policy stay in the call.
- **The DNS client of Linux reads the search list and the options of resolv.conf:** `search`, `domain`, `ndots`, `timeout`, `attempts`, `rotate`, and `edns0`, as glibc does (ztcl#1279). Under the `allow` policy only a name of a host rule goes out in a query, also with a search name.
- **msgcat runs its script at its first use.** The capability `clock` no longer runs the script of msgcat in each interpreter and thread at the start: the first call of a command of msgcat runs it. A thread with `clock` now uses 0.34 MB less memory on Linux (ztcl#1276).
- **A `proc` over an imported command reaches its imports.** As in Tcl, each import of the command now runs the new proc, and a delete of the proc deletes the imports. Before, an import kept the old command.
- **C packages on macOS** (#1445): a failed `load` gives the text of dyld alone and opens with `RTLD_LOCAL`, as tclsh does on macOS. The checks of the C packages run on macOS, and CI has a macOS job for them.
- **A thread uses 250 KB less memory in a fast build.** The fast build (ReleaseFast) has no segfault handler, so it no longer gives each thread the 256 KiB alternate signal stack of the Zig standard library. On Linux an idle thread at the level `interp` now adds 0.58 MB in place of 0.83 MB, and 4,096 threads use 2.4 GB in place of 3.4 GB (ztcl#1276).
- **`ztcl::sysinfo`** reads the numbers of the host behind the new capability `sysinfo`: one `sample` gives the processors, the memory, the processes as one table, the disks, the volumes, the network, the GPUs, the battery, and the thermal pressure, as raw counters (#1414). macOS and Linux have a backend (#1413); Windows follows (#1415).
- **Fixes a run that never ends when a script ends with an idle thread:** `thread::wait` and `vwait` of the main thread waited while any other thread lived, also a thread that waited for a message with nothing to do, so `set t [thread::create]` alone kept the run alive. The main thread now waits only for a thread with work: a message in its queue, a script that runs, a timer, or a channel with a handler (ztcl#1254). With only idle threads, `vwait` gives `would wait forever`.
- **Fixes `clock` with an old zone name such as `:US/Eastern` on Linux and macOS:** a system with no such name in its zoneinfo (Ubuntu 24.04 with no `tzdata-legacy`) gave "time zone not found", where tclsh finds the name in its own data. The runner and libztcl now look up a name that the system lacks in the IANA data of the build (ztcl#1177).
- **The same math on each host** (#1444): `exp`, `log`, `log10`, `sin`, `cos`, `tan`, `cosh`, `sinh`, and `pow` of `expr` and of the point procs use a port of the functions of musl in ztcl, in place of the libm of the host. On macOS a result could differ by one ulp from Linux and from a point proc compiled to WebAssembly.
- **An import of an import follows the import in the middle.** `namespace forget` of the middle import, its delete, and the delete of its namespace now remove the imports made from it, as in Tcl (namespace-old-9.14, 9.18, and 9.19; ztcl#1471).
- **A new x86 or Arm CPU no longer fails a native build in `src/tls/aead.zig`:** a feature of the AES module with no check at run time, such as `amx_fp16` of a graniterapids CPU, turned the build into an error. Now the module is off for that build, and AES-GCM uses `std.crypto` (ztcl#1457).
- **No huge page for a small heap on Linux:** the first 16 MiB of arenas of the heap get `MADV_NOHUGEPAGE`, so with transparent huge pages set to `always` a `puts hi` no longer takes a page of 2 MiB for its first arena. A larger heap gets its next arenas with the default of the system (ztcl#1401).
- **A root folder in memory for an embedder (`ztcl.memfs`).** A build for a web page has no file system, so `memfs.mount` gives the interpreter a root folder in memory: `open`, `file`, `glob`, and `cd` work in it with the capabilities `channels` and `file`, as in a root folder of the host. The bytes count in the memory limit, the time of a change comes from the embedder or is 0, and the embedder loads the files and gets the path of each change to save them. On wasm32-freestanding the file and channel commands need `-Dmemfs=true`, so the other wasm files keep their size (ztcl#1475).
- **Smaller programs of `ztcl build` on Linux:** the copy of an ELF runtime drops its DWARF sections. A program built from the `ztcl` of a release, which has 44 MB of them, goes from 56 MB to 11 MB (ztcl#1456).
- **`ztcl code claude` records each session, and the guest uses a copy of the login:** at the end of a session the harness writes a zip to `~/.local/share/ztcl/sessions/REPO/issue-N/`, with the output of the terminal (asciicast 2), the transcript, and a manifest with the SHA-256 of each file and an Ed25519 signature in the format of `ztcl::meter` records. The issue is the number of `-issue` or of the git branch, and `-upload 1` attaches the zip to that issue with `gh issue comment --attach`. The record stays local by default, and `-record ""` turns it off. With `-isolation vm`, the guest gets a new copy of the login and the settings in place of the state folder of the host, so it needs no `/login`, and the harness deletes the copy at the end.
- **Fixes the time of `dict get` on a list that another value also holds:** each call made the pairs of the list again, so 2,000 lookups in a list of 2,000 pairs took O(n²) time (130 ms in a release build, where tclsh takes 1.5 ms). A list with unique keys now gets the mark of a dict at the first read, and the next reads use its hash table (ztcl#1448).
- **A test for `exec` with a relative or missing entry of `PATH`:** with `--exec-env PATH=relative-dir:/usr/bin:/bin`, `exec sh -c true` finds `sh` in a later full entry. The test also puts a `sh` in the relative folder to check that the search skips it, and covers a full entry that does not exist (ztcl#1227).
- **The usage lines of `ztcl`:** the runner, `build`, `compile`, and `top` write each optional part as `?...?`, as the other usage lines do (ztcl#1379).
- **Suites:** 38,897 tests of the Tcl 8.6.16 suite pass.

## v1.0.0-beta.9 (2026-12-04)

Host names in `socket`, `interp limit`, a crypto module, the first parts of a cloud client, `thread::create -stack`, three fixes of `lsort`, and smaller WebAssembly libraries.

- **`socket` resolves host names.** On Linux a DNS client of ztcl does the lookup: it reads the servers of the system, retries a truncated answer over TCP, and checks the question of each answer. On macOS, iOS, and Windows the resolver of the system does it. The network policy still checks each resolved address. A fuzz test covers the reader of DNS answers.
- **`interp limit`** sets the command limit and the time limit of a child interp.
- **`ztcl::crypto`:** `hash` and `hmac` on bytes with SHA-256, SHA-384, and SHA-512, verify of Ed25519 and ECDSA P-256 signatures, and sign with Ed25519. The module is not in the wasm builds.
- **Parts for `ztcl::cloud`:** an AWS Signature Version 4 signer, the load of AWS credentials for the `ztcl` program, a small XML reader for the answers of a provider, and a tar reader and writer. No cloud command is in this release yet.
- **Threads:** `thread::create -stack` sets the stack of a thread, and the default is 8 MiB. Windows reserves the stack and commits it on use. A program of `ztcl build` keeps the limit flags of threads in its manifest. A thread on Windows gets the root folder.
- **Fixes of `lsort`:** `-indices` with `-stride` gives the right indexes, `-real` rejects NaN, and `-nocase` stays in effect before a later `-ascii`.
- **Fixes `puts stderr` with the capability `thread`:** the line went to the standard output of the runner, as `ztcl --allow thread` and `ztk --allow thread` showed. The threads wrap the output of the host under one lock, and the wrapper now keeps its error output (ztk#868). `tests/stderr.sh` checks both streams with each single capability of `--allow`.
- **A process thread with no `socket` capability** gets a loopback of its own, and the UNIX sockets of the host are closed to it.
- **Fixes the depth check of `catch` in a coroutine:** the check counts from the base of the coroutine.
- **A hint for a built-in package:** `package require` of a built-in module names the capability when `package` is off.
- **Memory:** the word stack of an interpreter starts small and doubles each chunk, so a new interp and a new thread use less memory.
- **WebAssembly:** the libraries link with LTO, and a gate checks their sizes. The wasm build with no SIMD has only the scalar JSON reader. The garbage collector also runs in the bodies of loops. The node mode of the threads build takes file URLs.
- **Embedders:** a message hook for an embedder with its own event loop.
- **Terminal:** the termios of a terminal on Linux is read and set with ioctls.
- **The gate** runs each step of CI that can run on Linux.
- **Suites:** 38,863 tests of the Tcl 8.6.16 suite pass.

Known limits: on Windows, `info nameofexecutable` gives backslashes, and a runner with the name `tclsh` is not found by its name in each case (issue 1439); the sound devices of Linux, Android, and the web are not in this release; a boot image cannot be built yet.

## v1.0.0-beta.8 (2026-12-03)

Fixes for wrong results with no error, tests that find such faults, SQLite in the build, a Markdown reader, limits of threads for each isolation level, and `exec` with the environment of the user.

- **Fixes a wrong result of `lassign`, `foreach`, and `lmap`:** after a nested loop in a proc, the compiled form wrote to the wrong variable. A `foreach` lost its loop variable when its list came from `lmap`.
- **Fixes `string replace`** with a first index past the end of the string: it now gives the empty string where Tcl does.
- **Fixes the lookups of Tcl 8.6 in a namespace:** a `set` in `namespace eval` wrote to a global that was unset, and a link of a namespace was skipped.
- **A differential test against tclsh:** generated scripts of the core commands run in tclsh and in ztcl, in four modes and with threads, and the gate fails on a difference. It tests the laws of the manual pages and the plain path of each compiled command.
- **A check of each cache hit:** a build with `-Dcheck-caches` does the full lookup again at each hit of a call-site cache and stops on a difference. All 152 files of the Tcl suite pass with it, with the interpreter and with the JIT.
- **Threads:** each isolation level has its own count limit (256 for interp, 32 for process, 4 for vm), with a flag for each. `thread::create -memory BYTES` sets the memory limit of one thread. The limit flags have one parser that each program can use.
- **SQLite** builds from source with no C library, with its VFS and allocator in Zig. The capability `sqlite` turns on no command yet.
- **`ztcl::markdown`:** a Markdown reader with `html`, `events`, and `tree`, positions as character indexes, and limits.
- **`exec`** gives a program the environment of the user and the array `env`, as tclsh does, skips an empty or relative entry of `PATH`, and passes the error output to `puts stderr` with `-ignorestderr`. `puts stderr` goes to the standard error of the runner.
- **`file copy`** copies a link as a link, and copies a file or a folder of a zip mount to the disk.
- **`clock`** has the IANA zone data of tzdata 2026f in the build and reads the zone setting of Windows.
- **A project run** asks for the capabilities of a project at its first run and stores the answer.
- **The shell:** Tab puts the entries of the reference before the files, and an embedder can add a completion provider.
- **`dom`** in the wasm build: `-prevent`, `%mods`, `go`, `location`, and `scroll`. A key that the reader types in a text field stays in the field.
- **Audio engine:** the CoreAudio device of macOS and iOS, the default device of WASAPI, and the events of the audio session.
- **`thread::send`:** the docs say what a script that ends with `return` gives.
- **Tools:** `tools/wasm-size.py` measures the size of each part of `ztcl-host.wasm`.
- **Suites:** 38,827 tests of the Tcl 8.6.16 suite pass.

Known limits: `socket` resolves no host name, only a literal address, `localhost`, and the names of the hosts file (issue 1279); `interp limit` is absent (issue 1234); the sound devices of Linux, Android, and the web are not in this release; a boot image cannot be built yet.

## v1.0.0-beta.7 (2026-12-02)

A new shell, a script that asks for its capabilities, the sequencer of the audio engine, the first parts of boot images, and fixes for Windows and for `ztcl top`.

- **The shell:** the prompt keeps a fixed region under it, so the screen does not move. Tab opens a menu at the word, with the kind of each entry and one line of its reference. A usage line shows the synopsis with the argument at the cursor. F1, Alt-H, or `?NAME` opens the help of a command with its examples. In the place of a subcommand, Tab gives only subcommands.
- **A script asks for its capabilities:** lines `#: allow NAME ...` and `#: root DIR` before the first command name what a script needs. `ztcl` asks on the terminal before any code runs: yes, always for this file, or no. With no terminal it stops and names the flags. See [Limits](docs/limits.md).
- **A hint for a capability that is off:** `invalid command name "thread::create"` now has a second line in the report of the runner: the capability and the flag that turns it on.
- **`ztcl build` in a project folder** builds the project of `ztcl.project` with no arguments.
- **Audio engine:** `ztcl::audio pattern` and `ztcl::audio tempo`: steps, accents, swing, gaps, a count-in, tracks with a choke group, and tempo changes at a bar or a frame, with events of beats. Timing is exact in frames. All of it runs with the device `offline`; Windows has its sound device (WASAPI). The devices of the other systems follow.
- **`read N` counts characters:** a read of a count of characters from a file with CR LF line ends or UTF-8 text gave the wrong count. It now counts characters after translation, as tclsh does.
- **Windows:** `file mtime` and `file atime` with a time, `file attributes` with the Windows options, and `file readlink` of a junction. Guests of the Windows Hypervisor Platform have `-net nat` and one CPU for each count of `-cpus`.
- **Fixes `file delete -force` with a junction on Windows:** a delete of a folder went into a junction or a symbolic link inside it and removed files of its target. It now removes the link itself, as tclsh does. Update from an earlier beta.
- **`lsort`** accepts a unique prefix of an option, as Tcl does.
- **`ztcl top` and the observe service:** the client checks each field of a reply, cleans control characters from each text before it prints it, checks the owner of the socket or the pipe before it sends its token, and has a size limit for a reply. Update from an earlier beta if you use `ztcl top`.
- **`ztcl code claude`** takes more MCP servers with `-mcp-server`.
- **Boot images, first parts:** writers for the MBR, FAT32, squashfs, and the dm-verity tree with the same bytes for the same inputs, the first process `ztinit`, and the display and input devices of a VM. A full image comes in a later release.
- **Guest images:** from release 2 the images are signed with the runtime key, and each image release has the sources and the license texts of its parts.
- **Releases** build their targets in parallel, and each tag is a full release, marked as the latest.
- **Tools:** `tools/gate.tcl` runs each check of a merge with one line for each result.
- **Suites:** 38,813 tests of the Tcl 8.6.16 suite pass, and 12,712 of the Tcl 9.1.0 core files.

Known limits: the sound devices of Linux, macOS, iOS, Android, and the web are not in this release; a boot image cannot be built yet; `ztcl run` gives a project the capabilities of its project file with no question; named time zones on Windows are not in this release.

## v1.0.0-beta.6 (2026-12-01)

A fix for the Windows programs and for a speed fault of beta.5, the tool `ztcl top`, a faster `lsort`, and the first device APIs.

- **Fixes the start of the Windows programs:** `ztcl.exe` loaded the libraries of the Windows Hypervisor Platform at its start. On a PC without that feature, the program did not start, and Windows searched other folders for the library. The libraries now load at the first use of `ztcl::vm`, and only from the system folder. Each release from beta.1 to beta.5 has this fault. A check in CI reads the libraries that a Windows program loads at its start.
- **Fixes a speed fault of beta.5 with long strings:** an `append` to a string of some megabytes copied the string after each collection. 200,000 lines of `format` and `append` took 42 s in beta.5 and take 0.06 s now. A test and a CI job grow a string, a list, a dict, and a byte array to many megabytes.
- **Adds `ztcl top` and the observe service:** `ztcl --observe script.tcl` opens a local socket for the same user, with a token, and `ztcl top` shows the interpreters, the threads, the memory, the call stacks, and the WebAssembly instances of the program in the terminal, with the keys of vim and the mouse. A program with the service on gives the same output, compute units, and memory counts as with it off.
- **A faster `lsort`:** numbers sort with a radix sort, and strings with runs and merges. A list of 1,000,000 integers sorts about three times faster, and a list that is in order about five times faster. `-command` keeps its order of calls.
- **Device APIs, a first step:** `ztcl::device`, `ztcl::location`, `ztcl::motion`, and `ztcl::audio` with its audio engine, each behind its own capability, and the WIT package `ztcl:device` for WebAssembly apps. A fake host runs the examples in the tests.
- **The WebAssembly engine compiles on arm64:** the JIT of the engine runs on arm64 macOS and Linux, for the integer instructions. All 27,412 tests of the specification pass with it and without it.
- **Projects:** `ztcl test` runs the tests of the project of the folder.
- **`ztcl::tui`, a first part:** frames, labels, and buttons of Tk in a grid of cells, with `pack`, `bind`, and a test backend, behind the capability `tui`. It is a start, not a complete toolkit.
- **`ztcl::vm`:** a terminal program runs in a guest on Windows (`ztcl::pty spawn -isolation vm`). An isolated thread of the level vm starts again on Linux: the runner had 256 MB of fixed memory that a guest could not hold. The error of such a thread now says why the guest did not start. The guest image has a tools disk in the build, and the released image has its source code and license texts on its release page.
- **Compatibility:** `info cmdtype`, `string is integer` and the index arithmetic of Tcl 9 with large integers, the cursor of `binary format`, each count of `binary scan`, unique prefixes of the subcommands of `binary`, `max` and `min` with any count of arguments, `msgcat` with the locale of the environment, and the error texts of an ensemble. The Tcl suite passes 38,801 tests of 8.6.16 in all 152 files, and 12,712 tests of the 37 core files of 9.1.0.
- **Each night:** a job runs the benchmarks and opens an issue when a task is slower two nights in a row, and a job runs the Tcl suites of 8.6, 9.0, and 9.1 and keeps the counts.
- **Docs:** a new first screen of the site, a page for each debugging tool, the guide Translations, and one form for command text on each page.

Known limits:

- `ztcl build` with no arguments does not read the project file yet: give it the script and `--embed` for each folder of the project. The README of a new project says otherwise.
- `ztcl build --aot` needs a runner from `zig build -Daot-region`, and `ztcl::vm image fetch` needs a runner from `zig build -Dvm-fetch`. The released programs have neither.
- `lsort -indices` with `-stride` gives one index for each group, where Tcl gives each index of the group.
- The guest network of `ztcl::vm` on Windows and the shell with the new completion menu are not in this release.

## v1.0.0-beta.5 (2026-11-30)

Binary data with no string copy, projects with `ztcl init` and `ztcl run`, `clock` as in tclsh, and the first steps of code compiled ahead of time.

- **Binary data is much faster:** a value has a byte array form. A binary `read`, `binary encode`, `binary decode`, `binary scan`, and a binary `puts` use the bytes with no conversion to a string. A base64 round trip of 16 MiB went from 137 ms to 17 ms on the test machine, and a binary copy of 64 MiB from 478 ms to 52 ms. The compute units of a script do not change.
- **Projects:** `ztcl init` writes a tool or a library project from a template, and `ztcl run` runs the project of the folder with only the capabilities of its project file. The parser reads `ztcl.project` and runs no command from it. The design of packages has the sandbox rules of a fetch.
- **`ztcl::tensor` for language models:** `tensor read` puts the bytes of a channel straight into a tensor, and `linear`, `attention`, `rmsnorm`, `rope`, `argsort`, `cumsum`, and `reserve` cover the decode loop. `--tensor-threads` sets the threads of `linear`, and the result does not depend on the count. A small language model in Tcl now runs faster than its C reference built with fast-math on the test machine, with the same output.
- **`clock` as in tclsh:** the local time zone comes from `TCL_TZ`, `TZ`, or the system, also in the browser. In Tcl 9.1, `clock scan` checks the date and the time and gives the errors of tclsh.
- **Compatibility:** `info frame`, `chan configure -stat`, the key order of `file stat`, and `exec -encoding` of Tcl 9.1. The Tcl suite passes 38,743 tests of 8.6.16 in all 152 files, and 12,538 tests in the core files of 9.1.
- **Ahead of time, first steps:** `ztcl build --aot` puts the compiled code of each proc into the program on arm64 macOS, so the program needs no executable memory at run time. Other targets follow.
- **Docs:** each command of the reference has its own page, with groups for I/O, files, time, and introspection, and each example runs in the tests. The menu follows the order that a new user needs. New pages: use cases, projects, and performance numbers for v1.0.0-beta.4.
- **Fixes:** the error of a bad option of `exec` has the text of tclsh. A process thread on macOS with a write list opens a PTY.
- **Project:** PROCESS.md has the work model, and DISCUSSIONS.md says how to report a bug or propose an idea.

Not in this release: the package fetch, `ztcl test`, AOT on Linux and Windows, and a GPU path for `ztcl::tensor`.

## v1.0.0-beta.4 (2026-11-29)

The first builds for Android and iOS, a tensor value, faster list loops, and a VM interface for WebAssembly modules.

- **Android and iOS, a first step:** the runner and libztcl build for Android (arm64 and x86_64) with the NDK, and `zig build ios` builds a static library with a C API for iOS devices and the Simulator. An iOS build has no JIT. The suite passes in the Android emulator with the same counts as on Linux. No Android device with arm64 ran the tests yet. The page is `docs/android.md`.
- **Adds `ztcl::tensor` and a tensor value:** typed arrays (f32, f64, i32) with shape, slices, arithmetic with broadcasting, matmul, reductions, and `tensor map` with one expression for each element. A tensor counts against the memory limit, and each operation charges compute units from the shapes.
- **Faster list loops:** `foreach` and `lmap` over two or more lists are compiled, as are `lindex` and `lset` with several indexes. A loop over two lists of 1,000,000 doubles went from 138 ms to 28 ms on the test machine. In 9.1, a variable or a literal word with the canonical text of a double keeps the double.
- **Adds `ztcl::wasm::host`:** a WebAssembly module in the engine of ztcl gets the import family `vm` and starts microVMs, when the host has the capability `vm` and grants it. The examples are in Rust and Go.
- **Fixes `ztcl compile --wasm` in a release:** each archive and the Homebrew formula now have the runtime `ztcl-aot.wasm`.
- **Security fixes:** an entry of the `exec` allowlist with a full path no longer allows each command of a multi-call program such as busybox. The console and the agent of a microVM no longer hold a stop with no end. Limits for the values of a guest in the file share, the virtio queues, the NAT stack, and the snapshot restore. `ztcl::vt` pays compute units and counts its pages toward the memory limit.
- **Compatibility:** `gets` and `read` clear the end of input, so a script reads lines that arrive later in a file. A variable link in `namespace eval` makes a variable of the namespace. `lindex` checks each later index. A compiled `foreach`, `lmap`, and `dict for` give the errorInfo lines of tclsh.
- **Faster:** `dict update`, `dict with`, and `dict unset` write in place (20,000 updates: 880 ms to 14 ms). `string index` on a long string with a character above ASCII, an ensemble with no map, `string compare` of two strings with a common start, and the string form of a nested list.
- **Fixes:** a thread at the isolation level `process` starts when its creator has `file` and `clock`. On arm64, `string length` is correct in a build for a CPU with SVE. `ztcl build` works with a Debug runtime.
- **Metering:** the setup of a capability uses no compute units, so the units of a script do not depend on the capability set.
- **The `ztcl` program:** it acts as tclsh under the names `tclsh`, `tclsh9.1`, and `tclsh8.6`. Adds `ztcl doc`, `ztcl code` with `ztcl code claude`, `--help` for each subcommand, and one page for the program (`docs/cli.md`).
- **Packaging:** Scoop and winget manifests for each release.
- **Docs:** a new security page with the trust boundary, a capability table from the code, and the known limits.

Not in this release: the native APIs for a phone (`ztcl::android`, `ztcl::ios`), a GPU path for `ztcl::tensor`, and code compiled ahead of time in `ztcl build`.

## v1.0.0-beta.3 (2026-11-28)

A fix of a fault of v1.0.0-beta.2 that deletes files, and the first tools of the `ztcl` command.

- **Fixes a loss of files:** in host mode, `file delete -force DIR` went into a folder behind a symbolic link in DIR and deleted the files of the target. It now removes only the link, as tclsh does. The root folder mode (`--root DIR`) did not have the fault.
- Fixes on macOS: the `stat` of host mode follows a symbolic link, so `file mkdir` under `/tmp` works.
- Adds `ztcl env` (the settings of the host and the build, also as JSON), `ztcl bug` (a new issue with the output of `ztcl env`), and `ztcl bench` (a runner for the procs of `*_bench.tcl` files, with the time and the compute units of one call, and a comparison with an older run).
- Adds `readFile`, `writeFile`, and `foreachLine` to the 9.1 mode (TIP 670).
- A script that needs the package Tk gets a hint that names ztk.
- The tree has `.mcp.json`, which starts `ztcl debug --mcp` for an agent.

## v1.0.0-beta.2 (2026-11-28)

The second beta of ztcl 1.0: more of Tcl 9.1 in the 9.1 mode, the tools of `ztcl code`, and fixes of differences from tclsh. A tclsh 8.6.16 and a tclsh 9.1.0 gave the expected results of the fixes.

- Adds the module `ztcl::code` and the program `ztcl code`: tools to search, read, edit, and run a source tree with short output, for a coding agent. See [ztcl::code](docs/modules/code.md).
- Adds to the 9.1 mode: `const`, `info constant`, and `info consts` (TIP 677); `subst -backslashes`, `-commands`, and `-variables`, and `regsub -command` (TIP 463, 712); the sizes of `format` and `scan` and the field `C` of `binary scan` (TIP 586, 697); `int()` with each digit (TIP 514); indexes of 64 bits (TIP 616, 626); the `auto_execok` and `exec` changes for Windows (TIP 753). `trace variable`, `trace vdelete`, and `trace vinfo` are absent in the 9.1 mode, as in Tcl 9 (TIP 673).
- Fixes `regexp` and `regsub`: a lookahead added its text to the match, a group inside a lookahead added a capture, and an empty match at the end of the text or a `-start` index at or after the end differed from tclsh.
- Fixes `binary decode base64` and `binary decode hex` for text with characters outside the alphabet, padding in the middle, and a last hex digit with no pair.
- Fixes `format`: a precision above 17 digits for a double gives the exact digits, `%llo` gives the correct digits for an integer above 64 bits, and the alternate form of such an integer has its prefix.
- Fixes `try`: a `catch` in the `finally` script no longer drops the error code of a `return -code error` in a handler.
- Fixes `thread::create -isolation process`: the unused compute units of the thread go back to the group. On Windows, the thread starts when the environment has no user folders.
- Fixes on Windows: a large output to a pipe of MSYS2, a blocking read of a `ztcl::pty` channel, and three cases of `ztcl::watch`.
- Fixes on macOS: with a root folder, `file attributes -permissions` on a symbolic link is an error, as on Linux.
- `ztcl::typeset` and `ztcl::pdf` check more of their arguments and give error codes for them.
- An error at the top of a file shows the lines of `for`, `while`, and `if` in its trace.

## v1.0.0-beta.1 (2026-11-28)

The first beta of ztcl 1.0. ztcl follows Tcl 9.1 by default (the breaking change below), and adds `ztcl::vm` (Linux guests on Virtualization.framework, KVM, and the Windows Hypervisor Platform), isolated threads, `ztcl::meter`, `ztcl::agent`, `ztcl::tls`, `ztcl::pdf` and `ztcl::typeset`, libztcl with the C API of Tcl 8.6, `ztcl debug` with a DAP server, the JIT on by default, and native Windows builds with `exec`, pipelines, ConPTY, and the sandbox of isolated threads.

- **Breaking:** ztcl follows Tcl 9.1 by default: the `ztcl` runner, the programs of `ztcl build` (also with `--wasm` and `--strip`), the WebAssembly builds, and the hosts of `ztcl::wasm package`. A child interpreter and a thread, also an isolated one, start with the release of their parent. A script of 8.6 can break on these differences: an integer with a leading zero is decimal (`010` is 10, and only `0o10` is octal), a bad byte in an encoding is an error (the profile `strict`), a relative variable name in `namespace eval` does not find a global variable, `glob` with no match gives an empty list, a path that starts with `~` is not in `$env(HOME)`, and `tcl_precision` and `string bytelength` are absent. Run such a script with `ztcl --tcl 8.6`, `ZTCL_TCL=8.6`, or `ztcl build --tcl 8.6`. The compute units of a script can differ between the releases, so a `--compute` limit can need a change. libztcl, the drop-in libtcl8.6, stays at 8.6: `Tcl_CreateInterp` gives an interpreter of 8.6. See [Tcl 9.1 and Tcl 8.6](docs/tcl91.md).
- `ztcl-shell.wasm`, the build of the shell and the live examples of the site, has `ztcl::typeset` and `ztcl::pdf` (255,185 bytes more; `ztcl.wasm` grows by 749 bytes and has neither). The JS module has the option `files` of `Interp.create` and `WorkerInterp`, `setFiles`, `fileNames`, and `readFile`, and the wasm channels of `open name rb` give a character for each byte, so a script in the page reads a font and writes a PDF that the page reads back. See [WebAssembly](docs/webassembly.md).
- Adds the modules `ztcl::pdf` and `ztcl::typeset`. `ztcl::pdf` writes PDF files with embedded subsets of TrueType fonts, kerning and ligatures, PNG and JPEG images, links, and an outline. `ztcl::typeset` breaks paragraphs with the total-fit algorithm of Knuth and Plass, hyphenates with the patterns of Liang, and lays out Markdown into PDF pages. See [Typesetting in Tcl](docs/typesetting.md) and [PDF documents](docs/pdf.md).
- Adds `book/` and `zig build book`: the sample chapter of the ztcl book, typeset by `ztcl::typeset`, with each example run and checked at build time.
- Adds the module `ztcl::vm`: a small Linux guest on Virtualization.framework (macOS), a KVM monitor of ztcl (x86-64 Linux), or the Windows Hypervisor Platform (x86-64 Windows), with no QEMU. A script runs programs in the guest with `exec` (`-binary` for binary input and output), gives it folders with `-share`, and talks to it over vsock. `listen` takes the connections of a guest to the host. `-net nat` gives the guest a virtio-net device on a user-mode NAT of ztcl (KVM and macOS), and the network policy of the interpreter checks each host address and the DNS. On Windows a share is virtio-fs with a DAX window. `image fetch` and `image update` get a signed guest image over HTTPS (the highest release when no version is given), the store checks its signature and its dm-verity root, and `create -image` boots it from a pool of booted guests. `snapshot` writes a KVM guest to a file, and `create -snapshot F -count N` restores it as N clones. See [the guide](docs/vm.md) and [the module page](docs/modules/vm.md).
- Adds isolation levels for threads: `thread::create -isolation process` runs a thread in a child process in the sandbox of Linux, macOS, or Windows, and `-isolation vm` runs it in a guest of `ztcl::vm` on KVM. `thread::transfer` gives an isolated thread a file or a socket. `thread::create -caps LIST` gives a thread a subset of the capabilities of its creator. See [Isolated threads](docs/isolation.md).
- Adds the module `ztcl::meter`: the compute units, wall time, CPU time, memory, and I/O of each thread and child interpreter, and signed records of them. `thread::create -meter NAME` counts a thread in a meter. See [Metering](docs/metering.md).
- Adds the module `ztcl::agent`: an LLM agent loop in an isolated thread with no capability. The loop has only the data and the tools that the host gives it. See [Sandboxed agents](docs/agents.md).
- Adds the module `ztcl::tls`: `ztcl::tls socket` opens a TLS 1.3 client channel on the TLS code of ztcl, with X.509 chain checks, the trust store of the system, SNI, and ALPN. The TLS 1.3 server handshake is in `src/tls/` with the RFC 8448 traces, and no command uses it yet. See [TLS 1.3](docs/tls.md) and [the module page](docs/modules/tls.md).
- Adds the module `ztcl::disasm`: the bytecode of a proc, a lambda, or a script under the source line of each command, and with `machine` the machine code of the JIT for each range. See [the module page](docs/modules/disasm.md).
- Adds `ztcl debug --dap`, a debugger for editors on the Debug Adapter Protocol: breakpoints, steps, the stack, hot reload, pause, error breakpoints with the filters `error` and `uncaught`, and a stop for each thread. See [Debugging](docs/debugging.md).
- Adds a Tcl release switch: Tcl 9.1 by default, and Tcl 8.6 with `ztcl --tcl 8.6`, `ZTCL_TCL=8.6`, `ztcl build --tcl 8.6`, `interp create -tcl 8.6`, or `Interp.create({tcl: "8.6"})`. The 9.1 release has the new list commands, the math functions, `lsearch -stride`, `switch -integer`, the new `expr` operators and number forms, and the `-profile` option of channels. See [Tcl 9.1 and Tcl 8.6](docs/tcl91.md).
- Adds libztcl, a shared library with the C API of Tcl 8.6: the stubs tables, `load` of C packages, and the slots of objects, interps, commands, channels, namespaces, hash tables, and parse. A program that links libtcl8.6 runs on it with no new build. `zig build libztcl --prefix PREFIX` installs a development kit with the headers, the stub library, `tclConfig.sh`, and the `pkg-config` files. See [libztcl](docs/libztcl.md).
- Opens serial ports as channels on Linux, macOS, and Windows, with the `fconfigure` options `-mode`, `-handshake`, `-xchar`, `-ttycontrol`, `-ttystatus`, and `-queue` of Tcl. In the browser, `ztcl-host.wasm` gives the ports of Web Serial as channels.
- Adds the commands `dom` and `web::` to `ztcl-host.wasm`. A script in a web page reads and changes the elements below one root element, runs a script for an event, and calls the Web APIs of the page through a table of their Web IDL. See [Tcl in a web page](docs/dom.md) and [the module page](docs/modules/web.md).
- Adds `ztcl::notify` (the notifications of the system), `ztcl::mac::keychain` and `ztcl::mac::defaults` on macOS, and `ztcl::win::credential` and `ztcl::win::folder` on Windows. Each command has its own capability.
- Adds `interp cancel` and the C functions `Tcl_CancelEval` and `Tcl_Canceled`.
- Keeps the surrogate halves of a string, and adds the `unicode` encoding of channels and `source -encoding`.
- Adds an asynchronous I/O loop for the HTTP server of issue [#27](https://github.com/beetlebugorg/ztcl/issues/27): io_uring with an epoll fallback on Linux, and kqueue on macOS. Adds the server side of HTTP/2 with HPACK (RFC 7541), checked with h2spec and the HPACK corpus. No Tcl command uses them yet.
- Adds a PKGBUILD for Arch Linux in `packaging/arch/ztcl-git`. It builds `main` with the `zig` package of Arch. See [Install](docs/install.md#arch-linux).
- Changes `errorInfo` to the form of tclsh 8.6: one command for each evaluation, with the context lines of `eval`, `uplevel`, loop bodies that Tcl does not compile, `switch` arms, and `try` handlers, and the line of the failed command in the proc body. Adds `-errorstack`, `info errorstack`, and `info hostname`. The list of `info` subcommands is the list of Tcl 8.6. `set` of a variable in a namespace that does not exist is an error.
- Adds `coroutine` on arm64 Linux, with the stack switch of arm64 macOS. The arm64 Linux JIT job compares the output of `coroutine.tcl` and `owned_lists.tcl` with `tclsh` again.
- Fixes the memory limit check of a growth in place: it uses the full new length, as a copy to a new block does. Before, a script stopped at a different point with the JIT on and off when the system allocator grew a block in place in one mode only. The JIT fuzzer found it on arm64 Linux (seed 662). `jit-fuzz --replay FILE` runs a found file again, `--mem-runs N` gives each program N random memory limits, and `tests/jit/replay/` has the program.
- Adds the JIT on arm64 Linux, with tier 1 and tier 2. The region flushes the caches over the written pages with the line sizes of `CTR_EL0`. CI runs the unit tests, `tools/jit-diff.sh`, and the JIT fuzzer on an arm64 Linux runner for each pull request. `tools/jit-diff.sh` reads `JIT_DIFF_NO_OUT`.
- `thread::transfer` moves a file or a socket to and from an isolated thread on Linux, with `SCM_RIGHTS` as on macOS.
- Turns the JIT on by default, with tier 1 and tier 2, where the build and the system have it: in the runner, in `Interp.init`, in programs of `ztcl build`, and in threads of a creator with the JIT. A system that refuses executable memory runs the interpreter with no error. `--no-jit`, `--no-jit-tier2`, `ZTCL_JIT=off`, `Interp.disableJit`, and `ztcl build --no-jit` turn it off. `Interp.jitState` and the `state` field of `--jit-stats` give the reason. Removes the runner flags `--jit` and `--jit-tier2` and the flag `ztcl build --jit`.
- Adds record and replay to `ztcl debug`: `--record FILE` writes the inputs of the host (the clock, the clock of the event loop, the ready channels of a poll, and the bytes of each channel read) to a tape, and `--replay FILE` runs the script again with them, also with new probes. A replay that leaves the tape stops with the error code `ZTCL TAPE DIVERGED`. `--who-set VAR` and `--when VAR VALUE` answer questions over a run, and the report gives the first error ([Debugging](docs/debug/replay.md)).
- Adds `ztcl debug`: it runs a script with probes (`--probe`) and writes a short report with the error, the stack with the locals of each frame, the probes, and the last records, within a byte budget (`--budget`). `--explain` runs the script again after an error with a probe on each line of the proc of the error, and gives the last changes of its variables. `--json` writes the report as JSON. `ztcl debug --mcp` serves the tools `ztcl_run`, `ztcl_explain`, `ztcl_records`, and `ztcl_eval` over MCP. `ztcl::probe add` gets `-locals` ([Debugging](docs/debugging.md)).
- Adds the module `ztcl::probe`: probes on a proc, a line of a proc body, a command, a variable, or each error, with `-if`, `-capture`, `-stack`, and the limits `-count`, `-every`, and `-rate`. The records go in a ring buffer outside the memory limit, and `ztcl::probe records` gives them as dicts or JSON lines, with `-where`, `-since`, `-first`, and `-last`. A probe uses no compute units of the script. A body with probes runs in the interpreter, and the other procs keep their machine code ([module page](docs/modules/probe.md)).
- Adds the module `ztcl::vt`: the state of a terminal on libghostty-vt 1.0.2, which the build compiles from source with `-Dsimd=false` and links statically. A script feeds it bytes and reads back the rows, the cells, the cursor, the modes, and the dirty rows. It needs no capability. `-Dmod-vt=false` leaves it out. See `docs/modules/vt.md`.
- Adds `ztcl::pty` on Windows with a pseudo console (ConPTY): `spawn`, `resize`, `size`, `status`, `kill`, and `close`, with the program in the Job Object of `exec`. `kill` with `INT` writes Ctrl-C, and each other signal ends the job.

- Adds `exec`, `pid`, and command pipelines (`open "|cmd"`) on Windows. A bare name goes through the `PATH` and `PATHEXT` of `exec_host.env`, each program gets one full path before it starts, and the allowlist compares that path. A `.bat` or `.cmd` file is an error, because `cmd.exe` reads its arguments with other rules. Each pipeline is a Job Object, so a kill or the time limit ends each process that a program started. See `docs/dev/exec-windows.md`.

- Adds `ztcl::open` behind the new capability `launch` (`--allow launch`): a URL with the scheme `http`, `https`, or `mailto`, or a file, in the default app of the host. A file also needs `file`, and its path goes through the jail or host mode. On Windows it uses `ShellExecuteExW` on the final path of the file, and a file of a type that runs as code is an error. `Interp.launch_host` lets an embedder open the target itself. Linux and macOS give `ZTCL OPEN UNAVAILABLE` until their backends land.
- Adds `ztcl::win::registry` on Windows behind the new capability `registry`: `get`, `set`, `type`, `delete`, `keys`, and `values`, with the value types of the `registry` package of Tcl. It reaches only the keys of `Interp.registry_allow` (runner flag `--registry-allow`) and the keys below them.

- Renames the step limit to the compute limit, counted in compute units. The error is `compute limit reached`. The runner flags are `--compute`, `--thread-compute`, and `--threads-compute`. The Zig field is `Interp.compute_limit`, the thread limits are `compute_limit` and `total_compute`, the wasm exports are `ztcl_set_compute_limit` and `ztcl_compute_left`, and the JS option is `computeLimit`. The `--report` line gives `compute=`. The old names are gone. See `docs/limits.md#the-compute-limit`.
- Adds a host mode for the file commands: `file`, `open`, `glob`, `cd`, `pwd`, and `source` use the real paths of the host and follow symlinks, as tclsh does. The runner turns it on when `--allow` gives `file` or `channels` and no `--root DIR` came before it. `--root` turns the root folder jail on. An embedder gets the jail unless it calls `fsroot.setHost`. A child interp of a host-mode parent is in host mode too. Windows has drive letters and UNC paths.

- Renames the namespace of the built-in modules from `zt` to `ztcl`: `ztcl::json`, `ztcl::hello`, and `ztcl::hellonet`. The old names `zt::json`, `zt::hello`, and `zt::hellonet` are gone.
- Adds `ztcl build --wasm`: a copy of `ztcl.wasm` with Tcl scripts and read-only files in it, made with no Zig toolchain. `run()` and `Interp.run()` of `ztcl.mjs` run the scripts, and `allow: ["file"]` turns on `source` and `open` for the files under `//zipfs:/app/`. See `docs/webassembly.md`.
- Adds an interactive shell to the runner, with a line editor of its own: Emacs and vim keys, multi-line input, history in `~/.ztcl_history` with prefix and fuzzy search, completion, colors as you type, hints, bracketed paste, results in color, and `~/.ztclrc`. See `docs/shell.md`.
- Fixes the `exec` allowlist. A script could write a file at the path of an allowed program, and `exec` ran that file. `exec` now resolves each program to one full host path, checks the allowlist on that path, and runs only that path. A file below the root folder runs only from the new list `Interp.exec_host.allow_root` (runner flag `--exec-allow-root`). A relative `PATH` entry is an error.
- Fixes a crash of `file delete -force` and `file copy` on a deep tree in a coroutine. Both commands now walk the tree with a list on the heap, pay steps for each entry, and stop at 2048 levels. `file copy` of a folder into itself is now an error before the copy.
- Adds the module `ztcl::json`: a parser on the simdjson algorithm, `get` and `exists` on a path, `encode` with a schema, the builders, `pretty`, and the tcllib names `json` and `json::write`. See `docs/modules/json.md`.
- Adds tier 1 and tier 2 of the JIT on arm64 macOS.
- Runs threads in WebAssembly with Web Workers: `web/ztcl-threads.mjs` and the modules `ztcl-threads.wasm` and `ztcl-async.wasm`.
- Adds channels, sockets, the event loop, `exec`, and the root folder jail on arm64 macOS, and the jail on x86-64 Windows.
- Makes `thread::send` and `tpool::post` faster: an event wakes its futex only when a thread waits, and the job table of a pool has no tombstones.

## v0.2.0-beta (2026-11-25) and earlier

- Adds the capability `thread`: `thread::*`, `tsv::*`, `tpool::*`, and the mutexes and conditions of the Thread package, with limits for each thread. See `docs/threads.md`.
- Adds tier 2 of the JIT on x86-64 Linux, off by default: `--jit-tier2` and `--jit-tier2-count`.
- Adds the WebAssembly guide, the JS module, and the playground.
- Adds the module table and `package require` of built-in modules.
- Kills the whole process tree of a pipeline at the time limit: a cgroup on Linux, or a scan of /proc when the embedder cannot make a cgroup. A process that calls `setsid` no longer stays.
- Adds the `ztcl` package, the runner, the WebAssembly library, and the release workflows.
- Licensed under BSD-2-Clause.
- Adds the npm package `@beetlebug/ztcl`, with types, and a workflow that publishes it on a version tag. `Interp.create` and `WorkerInterp` load the `ztcl.wasm` file next to `ztcl.mjs` when no source is given. See `docs/dev/npm.md`.
- Names the instruction budget the step limit: the runner flag `--max-steps`, the `Interp` field `step_limit`, and the WebAssembly export `ztcl_set_step_limit`. This replaces the flag of v0.1.0-alpha. The error text is now `step limit reached`.
- Adds a hash table for dicts with 16 or more keys. A new key is amortized O(1).
- Adds `Interp.compact`, a reset that keeps the commands, procs, namespaces, and point programs.
- Adds big integers up to 2^20 bits. An integer that overflows 64 bits no longer wraps.
- Adds `bench/dictgrow.tcl` and the Tcl 9.1.0 baseline in `docs/dev/tcl9.md`.
- Adds inline bytecode for `llength`, `lindex`, `string length`, and `string index`.
- Dispatches bytecode from the end of each handler. The script benchmarks use 4% to 27% less CPU time from this change.
- Caches the list parse of a string for `llength` and `lindex`, and adds `bench/readloop.tcl`. That benchmark goes from 571 ms to 17.7 ms.
- Runs the noise of the point proc fast path on 8 lanes, keeps the corner hashes within a cell, and reads the input columns with no copy. The fuzzy skin proc goes from 23.5 to 14.8 ns for each point.
- Writes and parses the decimal text of big integers in steps of 19 digits. The Tcl 8.6.16 suite goes from 26 s to 4 s.
- Fixes the arena growth of `lindex` with an integer index.
- Replaces the arena with a heap and a conservative mark-and-sweep collector. A long loop holds a flat memory size. A value from `eval` is valid until the next call into the interpreter. Adds `Interp.hold`, `release`, `addRoot`, `removeRoot`, `collect`, the field `gc_on`, and the runner flags `--gc`, `--gc-stress`, and `--report`.
- Starts a collection only at a safe point, and makes a host call with no `enterHost` run with no collection.
- Reclaims memory in the WebAssembly build with precise roots at bytecode safe points. Adds `ztcl_set_gc_stress`, `tools/wasm-mem.mjs`, and `tools/gc-fuzz.py`.
- Adds tier 1 of a JIT compiler on x86-64 Linux, off by default: the build option `-Djit`, `Interp.enableJit`, and the runner flags `--jit`, `--jit-threshold`, and `--jit-stats`. Adds `tools/jit-diff.sh`, `tools/jit-perf.sh`, `tools/jit-asm-golden.sh`, the scripts of `tests/jit/`, and `suite.sh -j`.
- Moves each bytecode handler to a function that the interpreter and the JIT share.
- Fixes a use after free in `compact` for a string in `tcl_precision`. `compact` now returns `error.InterpBusy` for an interpreter with TclOO objects and ends each `hold`.
- Fixes variable traces and `vwait` on an `upvar` link to an array element.
- Fixes an overflow of `%` on the smallest integer and an underflow in the regexp match of a sequence.
- Adds `tools/suite.sh -a`, a scope for each of the 152 test files of Tcl 8.6.16, and `docs/dev/compatibility.md`. A test that did not run counts as blocked.
- Adds `tcl::mathop`, `tcl::mathfunc`, `tcl::prefix`, `trace`, `case`, `unknown`, `namespace path`, `namespace unknown`, `namespace forget`, ensemble options, array searches, `upvar` to an array element, `tcl_precision`, `binary` uuencode, the `subst` options, and the `-during` option of `try`.
- Makes the `string` commands and glob patterns work on characters.
- Adds `coroutine`, `yield`, `yieldto`, and `tailcall`. The stack switch exists for x86-64 Linux, arm64 macOS, and x86-64 Windows.
- Replaces the regular expression engine: ARE, ERE, BRE, and literal syntax, lookahead, and the leftmost-longest match in linear time.
- Adds the `%n$` forms of `scan` and `format`.
- Adds the optional capabilities `package` and `interp`, off by default.
- Adds the optional capabilities `clock`, `channels`, and `file`. `clock` uses a host callback. `file` and channels stay inside one root folder.
- Adds the optional event loop: `after`, `vwait`, `update`, `fileevent`, `interp bgerror`, and non-blocking channels. The time comes from a host callback.
- Adds the optional capability `socket` with a network policy from the embedder: `loopback` (the default), an allowlist of hosts, address ranges, and ports, or `any`.
- Adds TclOO: `oo::class`, `oo::object`, `oo::define`, `oo::objdefine`, `oo::copy`, `my`, `self`, `next`, `nextto`, mixins, filters, forwards, and `info object` and `info class`.
- Adds `encoding` to the channel capability, for the encodings with no table.
- Adds the optional capability `exec`: `exec`, `pid`, and command pipelines, with a program list, a time limit, and a fixed environment from the embedder. `exec` is not sandboxed.
- Adds `timerate` to the `clock` capability.
- Fixes `format`: the `h` size, `%#x` and `%#b` of zero, `%#e`, `%#f`, and `%#g`, a `*` width with `%n$`, zero padding of strings, and widths in characters.
- Accepts the options of `interp create` in any place.
- Adds `time` to the `clock` capability, and the runner option `--tclsh` for the child processes of the Tcl tests.
- Adds a test-only suite runner with commands that call real ztcl code.
- Sets the error codes of Tcl for arithmetic, argument counts, list syntax, and lookups.
- Fixes the eval after a memory error. A top-level eval that starts above the memory limit runs a collection first, and runs with only the hard cap while the live data stays above the limit.
- Adds channels, the event loop on sockets, and `socket` for x86-64 Windows. A file open gives an error there until the root folder jail is ported.
- Adds channels, the event loop on sockets, and `socket` for x86-64 Windows.
- Adds `file` and file channels for x86-64 Windows, with a root folder jail that walks each path and gives an error for each reparse point.
