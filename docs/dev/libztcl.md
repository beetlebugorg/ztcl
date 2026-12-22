# libztcl

libztcl is a shared library with the C API of Tcl 9.1 by default, or of Tcl 8.6 with `-Dtcl-api=8.6` (ztcl#2401). A program that links libtcl8.6 loads libztcl in its place and runs its Tcl on ztcl, with no change to the program (issue #246).

## Build and use

```sh
zig build libztcl
```

The step writes `zig-out/lib/libtcl8.6.so` on Linux (the SONAME is `libtcl8.6.so`), `zig-out/lib/libtcl8.6.dylib` on macOS (the install name is `@rpath/libtcl8.6.dylib`), and `zig-out/bin/tcl86t.dll` with `zig-out/lib/tcl86t.lib` on Windows, the names of a Tcl 8.6 with threads there.

`-Dtcl-api=9.0` or `-Dtcl-api=9.1` builds the C API level of that Tcl in place of 8.6 (ztcl#1359, `src/cext/api.zig`): `libtcl9.0.so`, `libtcl9.0.dylib`, or `tcl90.dll` (and `9.1`, `tcl91.dll`). The SONAME is the file name. On macOS the install name is `@rpath/FILE`, and the compatibility version and the current version are 8.6.0 and 8.6.16, 9.0.0 and 9.0.4, or 9.1.0 and 9.1.0: the linker of Zig writes no compatibility version, so `tools/macho-sign` writes both into `LC_ID_DYLIB` and signs the library again. An interp of `Tcl_CreateInterp` follows the release of the level (`info patchlevel` gives `8.6.16`, `9.0.4`, or `9.1.0`). Another value stops the build with `-Dtcl-api must be 8.6, 9.0, or 9.1`. A 9.1 build installs a kit: the headers of Tcl 9.1 (`packaging/libztcl/include9.1`), `libtclstub.a`, and a `tclConfig.sh`. Its `Tcl_InitStubs` follows the checks of Tcl 9: the magic value and the name `tcl`. A 9.0 build installs no kit (ztcl#1904).


### API levels

`zig build libztcl-all` builds the three levels in one call, each in its folder of the prefix: `tcl8.6/`, `tcl9.0/`, and `tcl9.1/` (ztcl#1904). No library exports two levels: a name such as `Tcl_NewStringObj` has a length of 4 bytes at 8.6 and of 8 bytes at 9. `tools/libztcl/levels.tcl PREFIX` builds `tests/libztcl/level.c` with the headers of each level, runs it on the library, and checks the patch level and a `Tcl_Size`. It skips 9.0, whose headers are not in `packaging/libztcl/` (ztcl#1366). `api.sh 9.0` checks that level with headers that it downloads, and `size9.sh` with C tests that need no header of Tcl 9.

Each level has its own stubs tables (ztcl#1360): `src/cext/table.zig` uses the slot file of `api.level` (`slots.zig`, `slots_9_0.zig`, or `slots_9_1.zig`, from `tools/cext/stubs.tcl`). The library exports the names of those tables, so a name of one level only is an export of that level only, and the table that `Tcl_InitStubs` gives a package has the magic of the level.

| | 8.6 | 9.0 | 9.1 |
|---|---|---|---|
| `TCL_STUB_MAGIC` | `0xFCA3BACF` | `0xFCA3BAD3` on a 64-bit target (`0xFCA3BACB` plus the size of a pointer) | the same as 9.0 |
| Exports on x86-64 Windows (`dumpbin -exports`, 2026-12-08) | 825 | 794 | 812 |
| Only at this level, for example | `Tcl_Eval`, `Tcl_StaticPackage`, `Tcl_Main` | `Tcl_GetBoolFromObj`, `TclZipfs_Mount` (also 9.1), `Tcl_GetString`, `Tcl_GetBoolean` (also 8.6) | `Tcl_GetMonotonicTime`, `Tcl_IsEmpty` |

`tools/libztcl/exports.sh [zig]` builds the three levels and checks these names with `nm` (Linux, macOS) or `dumpbin` (Windows, `DUMPBIN`). In Tcl 9, `Tcl_Main` is a macro of `Tcl_MainEx`, so the 9 levels do not export it. Tcl 9 declares `Tcl_InitSubsystems`, `Tcl_FindExecutable`, `Tcl_SetPanicProc`, and `Tcl_StaticLibrary` in `tcl.h` outside the stubs table, so the 9 levels export them from `app.extra9`; the first three give the patch level of the level.

At 9 (ztcl#1361) `Tcl_Obj.refCount` and `Tcl_Obj.length` are `Tcl_Size`, at the offsets of 8.6 on a 64-bit target (0, 8, 16, 24, and 32, checked at compile time), `Tcl_ObjType` has `version` and the 8 function pointers of Tcl 9 (112 bytes, each null in a type of ztcl), and `Tcl_Time.sec` is a `long long`. `Tcl_GetObjType` gives null for `int` and `bytearray`, and an int has the type `wideInt`. `tools/libztcl/size9.sh [zig]` builds the 9.0 and 9.1 libraries and runs three C tests on each: `tests/libztcl/size9.c`, the `Tcl_Size` slots that `_tkinter` calls, with each output variable filled with ones first, `tests/libztcl/new9.c` (ztcl#1362), the entry points of the next paragraph, and `tests/libztcl/tommath9.c` (ztcl#1363), the bignum functions of the paragraph after it.

The other public structs of `tcl.h` with another layout at 9 (ztcl#1362): `Tcl_DString`, `Tcl_Token`, `Tcl_Parse`, `Tcl_HashTable`, `Tcl_HashSearch`, and `Tcl_RegExpIndices` have `Tcl_Size` counts, `Tcl_Parse.incomplete` comes after `errorType`, `Tcl_HashTable.mask` is a `size_t` before `downShift`, a hash key proc gives a `size_t`, and `Tcl_CmdInfo` ends with `objProc2` and `objClientData2`, which `Tcl_GetCommandInfo` fills with a function that calls `objProc`. The sizes of 8.6.16, 9.0.5, and 9.1.0 are checked at compile time at the end of `src/cext/parse.zig`. `Tcl_CallFrame` also changes, but it is only used by slots of the internal table. The entry points that only Tcl 9 has and that `_tkinter` imports: `Tcl_GetBoolFromObj` and `Tcl_GetBool` write 1, 2, or 4 bytes as bits 1 and 2 of the flags say, and -1 for an empty value with `TCL_NULL_OK`; `Tcl_GetBytesFromObj` gives null and an error for a character above U+00FF; `Tcl_Char16ToUtfDString` converts UTF-16; and `TclZipfs_Mount` gives an error with the code `ZTCL ZIPFS`, as libztcl has no zipfs. A `Tcl_UniChar` is an `int` at 9.

The types of the slots at 9 (ztcl#1364): `tools/cext/stubs.tcl` writes the signature of each public slot of 9.0 and 9.1 into `src/cext/slots_9_0.zig` and `slots_9_1.zig`, with a letter for each `int`, `Tcl_Size`, and pointer to one. `abi.requireSizes`, called from `src/cext/stubs.zig`, compares the Zig function of each slot with its signature, and a build of 9.0 or 9.1 stops with a compile error such as `Tcl_AppendToObj: argument 3` for each slot that differs. A variadic slot that is an entry point of `src/cext/va.zig` (x86-64 Windows) has no parameter types, and the tests of `va.zig` check it. With `-Dcext=true`, `zig build test-cext-native` also runs the check at 8.6 and a test with a wrong function.

The bignum functions of Tcl 9 (ztcl#1363, `src/cext/tommath.zig`): at 9.0 and 9.1 libztcl exports the 54 `mp_` functions of `tclTomMathStubs` with the names `TclBN_mp_*` and the names of libtommath (`mp_init`, `mp_to_ubin`, and the others), as Tcl 9 exports them for a `_tkinter` built with `TCL_WITH_EXTERNAL_TOMMATH`. On Windows the build also makes `libtommath.dll` (`src/libtommath.zig`), whose `mp_*` exports jump to the `TclBN_mp_*` functions of `tcl90.dll` or `tcl91.dll`. An `mp_int` has the layout of `tclTomMath.h`, with 60-bit digits on a 64-bit target and 28-bit digits on a 32-bit one. Each function reads its operands into `std.math.big.int.Managed` and writes the digits of the result. `Tcl_NewBignumObj`, `Tcl_SetBignumObj`, `Tcl_GetBignumFromObj`, `Tcl_TakeBignumFromObj`, and `Tcl_InitBignumFromDouble` of the public table use the same `mp_int`. A big value of a script is its decimal text, so `Tcl_NewBignumObj` gives an int when the value fits in 64 bits.

The event functions (ztcl#1969, `src/cext/notify.zig`): `Tcl_DoOneEvent`, `Tcl_CreateTimerHandler`, `Tcl_DeleteTimerHandler`, `Tcl_QueueEvent`, `Tcl_ThreadQueueEvent`, `Tcl_ThreadAlert`, and on Unix `Tcl_CreateFileHandler` and `Tcl_DeleteFileHandler`. Each thread has a queue of `Tcl_Event`, its timers, its file handlers, and its interps of `Tcl_CreateInterp`. One `Tcl_DoOneEvent` runs the first queued event whose proc gives 1, else the due timers, else the ready file handlers, else one pass of the event loop of each interp (`after`, `fileevent`, and idle scripts), and without `TCL_DONT_WAIT` it waits for the next timer or a `Tcl_ThreadAlert`. `tests/libztcl/events.c` checks them at each level. An embedder with a loop of its own adds an event source of its thread with `notify.addSource` (`lib.notify` of `src/libtcl.zig`): its `run` gets each `Tcl_DoOneEvent` after the interps, its `next` joins the time of the wait, and its `wait`, such as the wait for a message of a window, replaces the wait on the queue for at most 20 ms. libztk adds the windows of its Apps this way (ztk#1680). The timers, the file handlers, and the sources of a thread are in `src/event.zig` (ztcl#2308). `Tcl_CreateEventSource` adds a source there whose pass calls the `setupProc` and the `checkProc`, then runs the first queued event. Before a wait the `setupProc` runs again, and the shortest time of its `Tcl_SetMaxBlockTime` calls limits the wait. `Tcl_DeleteEventSource` removes the first source with the same three values.

At 8.6 (ztcl#1968) a digit is an `unsigned int` with 28 bits on each target, as in `tclTomMath.h` of 8.6, and libztcl exports the five functions that a `_tkinter` of 8.6 imports: `TclBN_mp_init`, `TclBN_mp_clear`, `TclBN_mp_read_radix`, `TclBN_mp_to_unsigned_bin_n`, and `TclBN_mp_unsigned_bin_size`, with the bignum slots of the public table. `tests/libztcl/tommath86.c` checks them with the headers of the kit: 9 checks, the same on libztcl and on a Tcl 8.6 of MSYS2.

The kinds of values between C and ztcl (ztcl#1974): `Tcl_EvalObjv` runs its words as one command, and a word that is an int, a double, or a list reaches the command with that value, as in Tcl. The joined text of the words gives the other words and the trace of an error; `Host.eval_words` (`zside.evalWords`) compiles that text and puts the value of each such word in its literal. With `TCL_EVAL_GLOBAL` inside a running script, the command runs as `uplevel #0` of the list of the words. ztcl keeps an integer outside 64 bits as text, and C gets it as an object of the type named `bignum`, whose internal form is a copy of the text: `_tkinter` makes a Python int of such an object. As in Tcl, `Tcl_GetObjType("bignum")` gives null. `tests/libztcl/tkapi.c` checks both.

The packages of the C API (ztcl#1363): `Tcl_PkgRequireEx` of `Tcl` gives the patch level of the level (8.6.16, 9.0.4, or 9.1.0) and the stubs table. At 9 it also gives the same for `tcl`, the name that the stub library of Tcl 9 asks for, and `tcl::tommath` gives the table `tclTomMathStubs`, so `Tcl_InitStubs(interp, "9.0", 0)` and `Tcl_TomMath_InitStubs` of a package built with the stub libraries of Tcl 9 work. With `TCL9_SRC` set to the folder of a Tcl 9.0 source release, `tools/libztcl/size9.sh` builds `tests/libztcl/stubs9ext.c` with `tclStubLib.c`, `tclTomMathStubLib.c`, and the headers of that release, and `tests/libztcl/stubhost9.c` loads it and calls its bignum command.

The import table of Python's `_tkinter` (ztcl#1365): `tools/libztcl/api.sh LEVEL [TCLSRC]` compiles `tests/libztcl/tkapi.c` against the five headers of the Tcl release of the level (`tcl.h`, `tclDecls.h`, `tclPlatDecls.h`, `tclTomMath.h`, and `tclTomMathDecls.h`, from TCLSRC, from the kit at 8.6, or downloaded from the tag `core-9-0-4` or `core-9-1-0`), with `TCL_THREADS` and `TCL_NO_TOMMATH_H` as `_tkinter.c` has them. The program calls each Tcl function of the table of the spec on ztk#880 once, with the variable types of `_tkinter.c`, and calls no Tk function. The script compares the Tcl names that the object imports (`nm -u`, or `dumpbin -symbols` on Windows) with the table of the level, so a header macro that changes a name fails there. Then it runs the program on libztcl and compares its 23 lines with `tests/libztcl/tkapi.want`; at 8.6 it does the same with the libtcl of the host (`pkg-config`, or the Tcl of MSYS2 on Windows) when there is one. The table has two names the spec lacks: `Tcl_AttemptAlloc` and `Tcl_Free`, the `attemptckalloc` and `ckfree` of `_tkinter.c`. The names that differ by level: at 8.6 `Tcl_Eval`, `Tcl_GetString`, `Tcl_GetStringResult`, `Tcl_AddErrorInfo`, `Tcl_GetBoolean`, `Tcl_GetBooleanFromObj`, `Tcl_GetByteArrayFromObj`, `Tcl_NewIntObj`, `Tcl_NewLongObj`, `Tcl_StaticPackage`, `TclBN_mp_to_unsigned_bin_n`, and `TclBN_mp_unsigned_bin_size`; at 9 the macros of these give `Tcl_EvalEx`, `Tcl_AppendObjToErrorInfo`, `Tcl_GetBool`, `Tcl_GetBoolFromObj`, `Tcl_GetBytesFromObj`, `Tcl_StaticLibrary`, `TclBN_mp_to_ubin`, and `TclBN_mp_ubin_size`, and Windows adds `TclZipfs_Mount`, `Tcl_Char16ToUtfDString`, `Tcl_DStringInit`, and `Tcl_DStringFree`. The `_tkinter.pyd` of python.org 3.13.17 and 3.14.10 imports a subset of the table of its level (ztk#889). Unix adds `Tcl_CreateFileHandler` and `Tcl_DeleteFileHandler` at each level. The Linux cext job of CI runs it at the three levels.

On x86-64 Windows the variadic slots have the entry points of `src/cext/va.zig` (ztcl#1367), the thread slots use an SRWLOCK, a CONDITION_VARIABLE, and CreateThread (`src/cext/pthread_windows.zig`), and `load` uses LoadLibraryW (`src/cext/dl.zig`). A program with `wmain` gets `Tcl_MainExW`, and the platform stubs tables have the layout of Windows there (`Tcl_WinUtfToTChar`, `Tcl_WinTCharToUtf`). The library has the cext code of `-Dcext=true` in it, so `load` of C packages works in each interp.

A program that links libtcl8.6 dynamically uses libztcl with `LD_LIBRARY_PATH`:

```sh
LD_LIBRARY_PATH=zig-out/lib /usr/bin/tclsh8.6 script.tcl
```

A program built for libztcl links it as libtcl8.6:

```sh
cc $TCL_INCLUDE_SPEC app.c -Lzig-out/lib -ltcl8.6 -Wl,-rpath,zig-out/lib
```

The step also installs the development kit of [docs/libztcl.md](../libztcl.md): the headers of Tcl 8.6.16 in `include/tcl8.6` (from `packaging/libztcl/include`, with no change), the stub library `lib/libtclstub8.6.a` (`src/tclstub.zig`), `lib/tclConfig.sh`, and `lib/pkgconfig/tcl.pc` and `ztcl.pc` (`addKit` in build.zig).

## What the library exports

`src/libztcl.zig` is the root of the library. Each named slot of the public, internal, and internal platform stubs tables (`src/cext/slots.zig`) is an exported function with the name of Tcl and the C ABI. A slot gets the function of the first group of `src/cext/stubs.zig` that has it: the same function that a C package reaches through the stubs table. A slot with no function gets a function that writes the slot name to the standard error and aborts:

```
libztcl: the program called Tcl_ServiceAll (slot 221 of the public stubs table), which ztcl does not have
```

So a program loads, and it stops at the first call of a missing function with the name of that function. The functions of `tcl.h` outside the stubs table are `Tcl_MainEx`, `Tcl_PkgInitStubsCheck`, and `Tcl_GetMemoryInfo`, from `src/cext/app.zig`, and `Tcl_Main` as a function for a program built against older headers. The libtcl8.6 of Arch Linux exports 884 functions. libztcl exports 815 functions. The 86 other functions of libtcl8.6 are the bignum functions of the tommath stubs table (`TclBN_*`) and 8 helpers of the Unix port (`TclpGetPwNam` and others).

## The interp of `Tcl_CreateInterp`

`src/cext/app.zig` has the slots of an application: `Tcl_CreateInterp`, `Tcl_DeleteInterp`, `Tcl_InterpDeleted`, `Tcl_Exit`, `Tcl_Finalize`, the exit handlers, and the startup script. An interp of `Tcl_CreateInterp` is a ztcl interp on the C heap. Its `Tcl_Interp` pointer is the shadow of `src/cext/cext.zig`, so the slots of the other groups reach the interp by its handle, as for a package.

The interp has the capabilities of tclsh in host mode: `package`, `interp`, `clock`, `channels` (with `stdin`, `stdout`, and `stderr`), `file`, `event`, `socket` (the network policy `any`), `exec` (with the environment of the process), `thread`, `random`, `env`, `sqlite`, and `cext`. It has the `exit` command, which calls `Tcl_Exit`. It has no memory limit and no compute limit. This interp is not sandboxed: it has the full power of the user, as in Tcl.

`Tcl_DeleteInterp` deletes the interp at once. Tcl waits for each `Tcl_Release` of the interp first. The delete flushes `stdout` and `stderr` and leaves the descriptors 0, 1, and 2 open for the program. `Tcl_Exit` runs the exit handlers, last in first, deletes each interp, and calls `exit` of the C library.

A call of `Tcl_Eval` (and the other script slots) with no script of ztcl running is a top-level eval (`Interp.evalTop`): it sets the scan range of the collector, and an error there sets `errorInfo` and `errorCode`, as in Tcl.

`Tcl_MainEx` follows the manual page of `Tcl_Main`. The first word of `argv` that does not start with `-` is the script, and `-encoding name fileName` gives the script with an encoding. The function sets `argv0`, `argv`, `argc`, and `tcl_interactive`, and calls the init function of the application. Then it runs the script, or the commands of the standard input one complete command at a time. In a terminal, it sources `tcl_rcFileName` first, shows each result, and shows the prompt `% `. An error of the script writes `errorInfo` to the standard error and ends the process with code 1.

## Threads, commands, and files

`src/cext/threads.zig` has the thread slots: `Tcl_MutexLock`, `Tcl_MutexUnlock`, `Tcl_ConditionWait` (with a time limit), `Tcl_ConditionNotify`, their finalize slots, `Tcl_GetThreadData`, `Tcl_CreateThread`, `Tcl_JoinThread`, `Tcl_ExitThread`, the exit handlers of a thread, `Tcl_GetTime`, `Tcl_Sleep`, the async slots, and `Tcl_InitNotifier`. A mutex and a condition are pthread objects. The first use makes them under one global lock.

`src/cext/cmds.zig` has `Tcl_CreateCommand` (a command with a string function), `Tcl_GetCommandInfo`, `Tcl_SetCommandInfo`, their forms with a token, and `TclRenameCommand`. The info of a command of ztcl has an object function that runs a copy of the command under a hidden name, so a new command with the old name (Expect does this for `close`) does not change what the saved function runs.

`src/cext/fs.zig` has the filesystem slots of the native filesystem: the path functions, the file functions over the C library, `Tcl_FSMatchInDirectory` over `glob`, and `Tcl_FSLoadFile` over `dlopen`. `Tcl_FSGetTranslatedStringPath` gives a copy that the caller frees, as its manual page says. A normalized path is its own normalized path.

A slot with no interp argument, such as `Tcl_OpenFileChannel(NULL, ...)` or `Tcl_GetStdChannel`, uses the interp of the last command. With no such interp, as in a server that reads its config before it makes an interp, libztcl gives the slot a hidden interp of the thread (`spareInterp` of `src/libztcl.zig`). The `ztcl` program of ztcl has no hidden interp. `Tcl_FindExecutable` keeps the absolute path of the program.

## Tests

| Command | What it checks |
|---|---|
| `tools/libztcl/check.tcl` | Builds `tests/libztcl/embed.c` against the libtcl8.6 of the host and against libztcl, and compares the output and the exit code of 10 cases: `Tcl_Main` with a script, `exit`, a script error, the commands of the standard input, `Tcl_CreateInterp` and `Tcl_Eval` with no `Tcl_Main`, the variadic functions of `tcl.h` called from C, the path slots (`tests/libztcl/paths.tcl`, with drive letters and `\` on Windows), and the array `env` with `exec`. On Windows (`TCLSH=/mingw64/bin/tclsh86` in Git Bash) it builds both programs with `zig cc`, compares the outputs with no CR, and adds 2 cases: `load` of `kitext.c` built with the stub library, and `Tcl_WinUtfToTChar` with `Tcl_WinTCharToUtf`. |
| `tools/libztcl/tclsh.tcl` | Builds the tclsh of `unix/tclAppInit.c` of Tcl 8.6.16 against both libraries and compares `tests/libztcl/tclsh-*.tcl` and the commands of the standard input. |
| `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl PREFIX [ZTCL]` | Builds `tests/libztcl/kit/kitext.c` with the variables of `PREFIX/lib/tclConfig.sh` and the stub library, as TEA does, and `kitembed.c` with `pkg-config --cflags --libs tcl`. It runs `kit.tcl` in `kitembed` on libztcl, in the `ztcl` program `ZTCL`, and in the tclsh of the host, and compares each output with `kit.want`. On Windows (Git Bash, `TCLSH=/mingw64/bin/tclsh86`) it builds `kitembed.exe` with the `tcl86t.dll` of the kit next to it and compares the outputs with no CR. |
| `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/libztcl/needs.tcl FILE...` | Lists the Tcl functions that a program or a library imports and that libztcl does not have, and ranks them by the count of files that need them. |

`embed.c` is a test program of ztcl. It uses the public API only: `Tcl_FindExecutable`, `Tcl_Main`, `Tcl_CreateInterp`, `Tcl_Init`, `Tcl_CreateObjCommand`, `Tcl_Eval`, the result slots, the variable slots, the list and number slots, and `Tcl_DeleteInterp`.

## Test subjects

The results of 2026-11-27 on x86-64 Linux. A subject runs; its source is not read unless its license allows it (Tcl and SQLite).

| Program | How it was built | Tcl imports | Missing | Result |
|---|---|---:|---:|---|
| `tests/libztcl/embed.c` | `cc` against the Tcl 8.6 headers | 19 | 0 | The 7 cases of `check.sh` give the output of libtcl8.6. |
| tclsh of Tcl 8.6.16 (`unix/tclAppInit.c`) | `cc` against the Tcl 8.6 headers | 5 | 0 | `tclsh-basic.tcl` (namespaces, regexp, clock, files, glob, `exec`, a socket on loopback, `vwait`, `exit`) and the standard input give the output of libtcl8.6. |
| `/usr/bin/tclsh8.6` of Arch Linux, unchanged | the package `tcl` 8.6 | 5 | 0 | With `LD_LIBRARY_PATH`, `tclsh-basic.tcl` gives the output of libtcl8.6. |
| tclsh of SQLite 3.54.1 (`tclsqlite3.c` with `-DTCLSH=1`) | `cc` | 71 | 0 | A script with a transaction, a function of Tcl, an array row, a blob, and an error gives the output of libtcl8.6. |
| `/usr/lib/whiptcl.so` of newt (a Tcl package that links libtcl8.6) | the package `libnewt` | 8 | 0 | Not run. |
| `expect` 5.45.4 of Arch Linux, unchanged | the package `expect`, extracted to a folder | 5 (and the stubs table) | | Loads `Expect`, and stops at the async slots and `Tcl_GetGlobalNamespace` (the stubs agent has the namespace slots). |
| NaviServer 5.0.3, unchanged | `./configure --with-tcl=KIT/lib` against the kit of [libztcl.md](../libztcl.md), and against the Tcl 8.6 of the host | 238 | 0 | Serves the static file, the ADP pages, and its index page on libztcl with the bodies and the log warnings of the build on Tcl. [The benchmark](#the-page-load-benchmark) has the numbers. |
| AOLserver 4.5.1, unchanged | `./configure --with-tcl=/usr/lib` and `make` | | | Does not build with GCC 15 against the Tcl of the host: `nsthread/pthread.c` has an implicit declaration of `pthread_getattr_np`, an error in GCC 15. So NaviServer, its maintained fork, is the subject. |

## The page-load benchmark

`zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/naviserver.tcl build TARBALL KIT OUT` builds NaviServer twice from its release tarball with no change: against the kit of `zig build libztcl --prefix KIT` and against the Tcl of the host. `tools/libztcl/naviserver.tcl bench KIT OUT` runs `tools/libztcl/httpload.zig`, a small load generator in Zig (the host has no `wrk` or `ab`), on four cases with keep-alive connections. The config is `simple-config.tcl` of NaviServer with a new port.

To run on libztcl, NaviServer needed these changes in libztcl (PR #502):

- The filesystem slots (`fs.zig`) and `Tcl_FindExecutable` with the absolute path. `nsd` finds its home folder from the path of the program.
- `Tcl_FSGetTranslatedStringPath` gives a copy that the caller frees, as its manual page says. A normalized path is its own normalized path.
- A channel slot with no interp (`Tcl_OpenFileChannel(NULL, ...)` for the config file) uses a hidden interp of the thread. `chan.last` no longer points to the shadow of a deleted interp.
- The create proc of a hash table with a null flag pointer only finds, as in Tcl 8.6. The `nsv` commands call it so.
- `Tcl_DStringAppendElement` with a null element appends an empty element, as in Tcl 8.6.
- The thread slots (`threads.zig`).

Results of 2026-11-27 on x86-64 Linux (8 cores, with other builds on the host, so the load average was 14). NaviServer 5.0.3 with its default 10 connection threads, libztcl in ReleaseFast. The ranges are of 3 rounds.

| Case | Connections | Tcl 8.6.16: requests/s | p50 ms | p99 ms | libztcl: requests/s | p50 ms | p99 ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| Static file, 4 KB | 20 | 6,054 to 9,566 | 2.08 to 2.60 | 4.32 to 16.62 | 7,618 to 8,618 | 2.38 to 2.65 | 4.40 to 4.73 |
| Small ADP page | 20 | 5,567 to 10,396 | 2.08 to 2.87 | 4.59 to 19.75 | 6,303 to 8,836 | 2.30 to 3.22 | 4.60 to 6.44 |
| ADP page with Tcl work | 8 | 358 to 1,062 | 6.89 to 19.15 | 18.02 to 64.33 | 2,060 to 2,317 | 2.81 to 3.35 | 11.94 to 14.00 |
| Small ADP page | 200 | 8,034 to 8,511 | 20.95 to 21.91 | 29.49 to 42.83 | 6,419 to 7,706 | 20.12 to 26.65 | 31.48 to 49.12 |

The resident memory of `nsd` after a round is 27 MB to 28 MB on Tcl and 248 MB to 255 MB on libztcl. Each connection thread of NaviServer has its own interp, and an interp of ztcl takes more memory than an interp of Tcl. This is the next item for servers.

### Profile and changes

`perf record --user-callchains` on `nsd` under `httpload` (this host allows user call chains only). The CPU time of `nsd` for each request (user and system time from `/proc`, divided by the requests) is steadier than the requests per second on this host, which had a load average of 14 to 26.

| CPU µs for each request | Static file | Small ADP page | ADP page with Tcl work | RSS after the runs |
|---|---:|---:|---:|---:|
| Tcl 8.6.16 | 98 to 105 | 123 to 128 | 3,295 to 3,370 | 28 MB |
| libztcl, first run | 111 | 148 | 1,260 | 247 MB |
| libztcl, this PR | 113 to 120 | 129 to 137 | 1,335 to 1,380 | 255 MB to 284 MB |

- The static file runs in the C code of NaviServer and libc. The functions of libztcl are 10% of its CPU (14% for libtcl8.6 on Tcl), mostly `Tcl_DStringSetLength` and `Tcl_DStringAppend` for the log, with the same work as in Tcl. The differences on this page are in the range of the noise of the host.
- On the small page, a `switch -glob` of the scripts of NaviServer parsed its literal list of patterns and bodies at each call (`cmdSwitch`, `listSlow`, `parseList`: 5% of the CPU). The compiler now keeps such a literal as a list value (`listSwitchBody` in `src/vm.zig`), as Tcl keeps the list form of a literal.
- A command of a C package looked up its own name at each call (`native.cmdC`). It now uses the command of the call site when the site is current.
- The memory is in the heaps of the 10 interps: a collection waits for 16 MB of heap in each interp, and each interp keeps up to 16 MB of free blocks. A threshold of 1 MB and a smaller margin after each collection gave 100 MB to 125 MB for 25% more CPU on the work page. Those changes are in the collector, so they are in issue #526 with the numbers. This PR only sets the first threshold and the free lists of an interp of `Tcl_CreateInterp`.
- The JIT is off in an interp of `Tcl_CreateInterp`.

## Missing functions by programs blocked

From `tools/libztcl/needs.tcl` on the subjects above. This list goes to the agent of the stubs tables (#1).

None of the subjects above imports a missing function now. The slots that Expect and NaviServer reach through the stubs table are in the table of the subjects.

## Not done

- The Unix helpers outside the four tables.
- The other functions of the notifier: `Tcl_ServiceEvent`, `Tcl_ServiceAll`, and `Tcl_DeleteEvents`.
- ztcl does not call `Tcl_AsyncInvoke` between commands yet.
- The memory of an interp: NaviServer on libztcl uses 9 times the memory of NaviServer on Tcl (issue #526).
- The JIT in interps of `Tcl_CreateInterp`, and compiled code shared across the interps of the threads.
- The legacy fields of `Tcl_Interp` other than the first four: `result` is an empty string, and a program that reads `interp->result` gets no text.
- On Windows: `tools/libztcl/tclsh.tcl` is not run there. A run on macOS. The macOS library builds (`-Dtarget=aarch64-macos`) and is not run yet.
- libztk, the library of Tk 8.6 for Python's `_tkinter` (ztk #223).
