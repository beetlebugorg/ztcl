# The Tcl C API

These pages are a reference of the C API of Tcl, the functions of `tcl.h`, for a program that embeds Tcl and for an extension. Each function has its signature, what it does, the owner of the memory and the reference counts, its errors, the releases of Tcl that have it, and an example. A user of Tcl and a user of [libztcl](../libztcl.md) read the same pages. The C ABI of ztcl itself, `ztcl.h`, is on [its own page](../embedding.md).

Each example is a whole program. `tools/docs/capi-check.tcl` builds it with the headers of Tcl 8.6 and `-DTCL_THREADS=1`, runs it on the `libtcl8.6` of Tcl and on libztcl, and checks that each output is the output on the page:

```sh
zig build libztcl -Dtcl-api=8.6 --prefix /tmp/libztcl
LIBZTCL=/tmp/libztcl/lib zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/docs/capi-check.tcl
```

A function has one of these tags when libztcl is not the same as Tcl:

- **ztcl extension**: a function or a flag that only libztcl has.
- **differs**: the same function with a different behavior in libztcl, with the difference.
- **not in libztcl yet**: a function of Tcl that libztcl does not have. Its example runs only on Tcl.

The pages:

- [Interpreters and results](interp.md): `Tcl_FindExecutable`, `Tcl_CreateInterp`, `Tcl_DeleteInterp`, `Tcl_Eval`, `Tcl_EvalEx`, `Tcl_EvalObjEx`, and the result of an interpreter.
- [Values](obj.md): `Tcl_Obj`, the reference counts, the strings, and the numbers.
- [Commands and errors](cmd.md): `Tcl_CreateObjCommand`, the checks of the words of a command, and the codes and messages of errors.
- [Variables](var.md): scalars, arrays, and linked C variables.
- [Lists and dicts](list.md): the items of a list and the keys of a dict.
- [Channels](chan.md): open, read, write, seek, and close a channel, and give it to scripts.
- [The event loop](event.md): timers, file handlers, idle handlers, and the event queue.
- [Dynamic strings](str.md): `Tcl_DString`, lists in C strings, patterns, and UTF-8.
- [Hash tables](hash.md): `Tcl_HashTable` with string and word keys.
- [Packages and stubs](pkg.md): the init function of an extension, `Tcl_InitStubs`, and the packages of a program.
- [Namespaces and child interpreters](ns.md): namespaces, exports, safe children, and aliases.
- [Threads](thread.md): threads, mutexes, conditions, and events for another thread.
- [Evaluation and expressions](eval.md): a command from its words, a file, expressions, and `Tcl_AllowExceptions`.
- [Encodings](encoding.md): conversions between UTF-8 and the bytes of another encoding, and the system encoding.
- [Characters](utf.md): the characters of a UTF-8 string, their case and classes, and `Tcl_UniChar` arrays.
- [Numbers and formats](format.md): numbers and booleans of strings, byte arrays, appends, `Tcl_Format`, `concat`, and ranges.
- [Handlers and data](handlers.md): exit handlers, `Tcl_Finalize`, deletion callbacks, associated data, async handlers, and `Tcl_InterpActive`.
- [Command tokens and traces](token.md): `Tcl_FindCommand`, the info of a token, and the traces of execution and of rename and delete.
- [Limits](limits.md): the limits of commands and of time, their handlers, and their granularity.
- [Variable traces and upvar](trace.md): `Tcl_TraceVar2`, `Tcl_UntraceVar2`, `Tcl_VarTraceInfo2`, and `Tcl_UpVar2`.
- [Saved state and return options](state.md): `Tcl_SaveInterpState`, `Tcl_SetReturnOptions`, `Tcl_GetErrorLine`, and `Tcl_TransferResult`.
- [Regular expressions](regexp.md): match an expression, compile it, and give the ranges of the match and of its groups.
