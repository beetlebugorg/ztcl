# API layers

This page audits each API layer of ztcl and ztk, and gives the target design and the plan of the move. The audit measured `origin/main` of ztcl at `c712b2bc` and of ztk at `8fb2c37b` on 2026-12-11.

The rule of the target: the core has one implementation of each rule of the language. Each API layer is a thin, typed wrapper over the functions of the core. Zig comptime makes the wrappers from the typed signature of each core function. No layer evaluates a script to do the work of a function, converts a value to text and back, or has a second parser or a second channel layer.

## The layers

| Layer | Files | Lines | Users |
|---|---|---:|---|
| The C API of Tcl 8.6, 9.0, and 9.1 (libztcl, C packages) | `src/cext/` | 23,015 | `load` of C packages, libztcl, libztk, `_tkinter` |
| The C API of ztcl | `src/capi.zig`, `src/api/ztcl.zig`, `tools/bindgen/` | 492 + 153 + 185 | `include/ztcl.h`, the Go and Rust packages |
| The C API of `ztcl::speech` | `src/speech/capi.zig` | 259 | `bindings/c/ztcl/speech.h`, Go, Rust |
| The native API of ztk | ztk `src/abi.zig`, `src/abi_fast.zig`, `bindings/c/abi/` (written by `tools/api-gen/`) | 528 + 256 + 30,537 | `ztk.h`, the Go and Rust packages |
| The C API of Tk 8.6 (libztk) | ztk `src/libztk.zig`, `src/libztk_tk.zig` | 598 + 62 | `_tkinter`, Pillow |

## Audit

### The kinds of code

Each line of a layer is one of three kinds:

- **ABI glue.** This code must stay. It has the C layouts (`Tcl_Obj`, `Tcl_HashTable`, `Tcl_Token`, `mp_int`), the reference counts, the calls of the procs of a `Tcl_ObjType` or a `Tcl_ChannelType`, the slot tables and their types, `callconv(.c)`, the `int` or `Tcl_Size` width of each level, and the bridge of the WebAssembly path.
- **Duplicated rules.** This code is a second implementation of a rule that the core has: numbers, booleans, indexes, list text, parsing, channels, encodings, regular expressions.
- **Round trips.** This code builds the words of a Tcl command, or the text of a script, and runs it, where a core function can do the work with a direct call.

### Measures

The rows of `src/cext/` count each file in the kind of most of its lines. A file of the second or third kind also has some glue.

| Layer | Glue | Duplicated rules | Round trips |
|---|---:|---:|---:|
| `src/cext/` (23,015 lines) | 8,435 lines: `abi`, `slots*`, `table`, `stubs`, `wasm_stubs`, `va`, `mem`, `dl`, `threads`, `hash`, `cext`, `app`, `cmds`, `zside`, `native`, and others | 7,963 lines: `parse` (2,118), `chan` (1,971), `tommath` (949), `strings` (897), `encoding` (575), `notify` (528), `fs` (505), `lists` (420) | 4,369 lines: `interps` (1,170), `vars` (710), `namespaces` (454), `regexp` (260), `errors`, `host` |
| `src/cext/obj.zig` (1,635 lines) | the objects, the result, the dynamic strings | the rules of numbers, booleans, and indexes | none |
| The C API of ztcl | the model and the exports | none | none |
| The native API of ztk | 791 option calls to the option engine | none | 593 calls that build Tcl words, and 49 callbacks that are named Tcl commands |
| libztk | the Tk records, the photo calls | none | 3 evaluations of script text |

In `src/cext/`, 105 places build the words of a command or a script and evaluate them: 41 in `interps.zig`, 40 in `namespaces.zig`, 11 in `host.zig`, 8 in `vars.zig`, and 5 in other files.

The C API of ztcl has no duplicated rule. Each function of it is written two times: one time in the model (`src/api/ztcl.zig`) and one time as an export (`src/capi.zig`). A comptime check (`src/capi.zig:457`) compares the two. The C API of `ztcl::speech` has no model: its header and its Go and Rust packages are hand-written.

The native API of ztk has 1,412 exported C functions in 92 files of `bindings/c/abi/`. api-gen writes these files as Zig text. Of the 1,412, 593 build a list of Tcl words and run it through `Ui.run`, `Ui.runText`, `Ui.runWidget`, or `Ui.runWidgetText` (ztk `src/abi.zig:218-260`). `src/abi_fast.zig` has a typed path for 10 of them.

### The 10 worst cases

1. `src/cext/chan.zig:271-280` (`run`): each operation on a channel of ztcl, such as `read`, `puts`, or `fconfigure`, puts the words in a `Tcl_DString` and evaluates the text through `host.host.eval`. The rest of the file (1,971 lines) is a second generic channel layer beside `src/chan.zig`: buffers, line ends, three encodings, transform stacks, and handlers.
2. `src/cext/parse.zig` (2,118 lines): a port of `tclParse.c` and `tclCompExpr.c` beside the parser of the core (`src/parse.zig`) and the expression parser (`src/expr.zig`). `scanNumber` repeats `value.parseInt` and `value.parseDouble`, and `findElement` repeats `value.parseList`. Line 990 runs a command substitution as script text (`host.evalText`).
3. `src/cext/namespaces.zig:86`, `:160`, `:183`, and 37 more places: each namespace slot builds the words of `::namespace` and evaluates them. A lookup runs `namespace exists` first.
4. `src/cext/interps.zig:280` and `:612`: a command trace and an execution trace of C are each a hidden Tcl command, `::tcl::cext::ctraceN` or `::tcl::cext::etraceN`. Lines 458, 720, and 1051 evaluate `::info` and `::interp` for the data of a command token and of the interp tree.
5. `src/cext/vars.zig:89` and `:103`: `Tcl_UnsetVar` and `Tcl_UpVar` evaluate `::unset` and `::upvar`. Line 225 makes each variable trace of C a hidden command `::tcl::cext::traceN`.
6. `src/cext/regexp.zig:83`: each regular expression slot evaluates `::regexp` with the options of the flags. A compile checks the pattern with `regexp -about`.
7. `src/cext/obj.zig:575-640`: `Tcl_GetIntForIndex` has its own index parser (`parseIndex`, `signedPart`, `decodeIndex`) beside `index` of `src/listcmd.zig:33`. `parseBool` (`obj.zig:718`) repeats `boolWord` of `src/expr.zig:519`. ztcl#2294 has more cases.
8. `src/cext/host.zig:586-618` and `:972-1020`: `Tcl_EvalObjv`, `Tcl_VarEval`, and `Tcl_EvalFile` join their words into script text. `Tcl_EvalObjv` keeps the values only when the host has `eval_words`. The `Host` record (`host.zig:110`) is a set of 12 calls, and 4 of them (`eval`, `eval_words`, `var_get`, `var_set`) give text or values to a script engine.
9. ztk `bindings/c/abi/style.zig:52-57` and 592 more calls: a call such as `ztk_style_remove` builds the words `ztk::style remove ID` and runs them. The Zig API does the same: `Widget.op` (ztk `src/api/Widget.zig:43`) and `Widget.pack` (`:132`) build words for the `pack` command, and `pack.command` (ztk `src/pack.zig:305`) parses them again. Each callback is a Tcl command `::ztk::abi::cbN` (ztk `src/abi.zig:323`).
10. ztk `src/libztk.zig:488-500`: `Tk_CreateWindow` makes the list `frame PATH`, converts it to text, and evaluates the text with `it.eval`. Lines 194 and 300 evaluate script text for `flush` and for `ZTK_SCRIPT`. The group `last` (line 590) has `Tcl_CreateCommand`, and `src/cext/cmds.zig:177` of ztcl has the same slot, so the copy of libztk does not run.

## The target design

### One declaration of each function

The core declares each function one time: a plain `pub fn` with a typed Zig signature and no surface types. A function of a rule gets no `*Interp` when it does not use the interp. It gives a Zig error, and an error set of the core has one `message` function that gives the text and the error code of each error.

```zig
// src/listcmd.zig
pub const IndexError = error{BadIndex};

/// The place of the index word `word` in a sequence whose last place is
/// `end`, by the rules of `level`.
pub fn indexOf(word: []const u8, end: i64, level: Level) IndexError!i64 { ... }

pub fn indexMessage(err: IndexError, word: []const u8) Message {
    return .{ .code = "TCL VALUE INDEX", .text = ... };
}
```

An API model lists the functions that a surface exports. An entry has the core function, the doc text, and the name on each surface. The doc text is a string of the entry, as the models of today have it (`src/api/ztcl.zig`, ztk `src/api/calls.zig`), because `@typeInfo` gives no doc comments.

```zig
// a file of the model
pub const get_int_for_index = api.Fn(listcmd.indexOf, .{
    .doc = "The place of an index word in a sequence.",
    .tcl_c = "Tcl_GetIntForIndex", // a slot of the Tcl C API
    .errors = listcmd.indexMessage,
});
```

### The adapters

An adapter is a comptime function. It reads the signature of the core function with `@typeInfo(@TypeOf(f)).@"fn"`, and it gives a new function with the types of one surface. There is one adapter for each surface:

- `tclSlot(entry)`: a slot of the Tcl C API at the level of `-Dtcl-api`, with `callconv(.c)`.
- `tclCommand(entry)`: a Tcl command: the parse of the arguments, the usage message, and the result.
- `cApi(entry)`: an export of the C API of ztcl, such as `ztcl_eval`.
- `ztkCall(entry)`: an export of the native API of ztk, such as `ztk_pack`.

The type of each parameter selects its conversion:

| Core type | Tcl C slot | C API of ztcl | Tcl command | Native API of ztk |
|---|---|---|---|---|
| `[]const u8` | `Tcl_Obj *` text, `const char *`, or a pointer and a `Tcl_Size`, by the letter of the slot | a pointer and a length | the text of the word | `const char *` |
| `Value` | `Tcl_Obj *` | a value handle | the word | none |
| a length or an index (`usize`, `i64`) | `int` at 8.6, `Tcl_Size` at 9.x (`abi.Size`) | `int64_t` | an integer word (core rule) | `int64_t` |
| `bool` | `int` | `int` | a boolean word (core rule) | `bool` |
| an enum | `int` | `int` | a word of the table, with unique prefixes (core rule of `Tcl_GetIndexFromObj`) | a C enum |
| a struct of `?T` fields | none | a pointer to a struct | `-name value` pairs | a pointer to a struct |
| `*Interp` | `Tcl_Interp *` | the handle | the interp of the command | `ztk_ui *` |
| `*Widget` | `Tk_Window` | none | the path word | `ztk_widget` handle |
| `Callback(E)` | a proc and its `ClientData` | a function and a context | a script | a function and a context |
| a result `T` | a pointer `*T` and an `int` code, by the slot | a pointer and a status | the result | a pointer and a status |

Errors go the same way on each surface. The adapter catches the Zig error and calls the `message` function of the entry with the arguments of the call. A Tcl slot sets the interp result and the error code and gives `TCL_ERROR`. A Tcl command gives the error of the interp. The C API of ztcl and the native API of ztk give the code of the error and keep the text for `ztcl_result` or `ztk_last_error`. `error.OutOfMemory` gives the out of memory path of each surface.

### The checks at compile time

`src/cext/abi.zig` has the check of today: `mismatches` compares the integer types of each Zig function of a slot with the signature letters of `slots*.zig`, and `requireSizes` stops a build of 9.0 or 9.1 on a difference. The adapter makes the C type of each parameter from the same letters, so the check moves into the adapter. A core type that has no conversion to the letter of the slot gives a `@compileError` with the name of the slot and the number of the argument. The check of `src/capi.zig:457` moves into `cApi` in the same way.

### Reference counts

A `Tcl_Obj` and a `Value` of the core have two kinds of memory. A `Tcl_Obj` has a reference count. A `Value` is in the heap of the collector (`src/gc.zig`). The bridge follows these rules:

1. A `Tcl_Obj` stays a C record with its own `refCount`. The macros of `tcl.h`, such as `Tcl_IncrRefCount` and `Tcl_GetString`, read and write `refCount`, `bytes`, and `typePtr` directly, so the record keeps the layout of Tcl.
2. From the core to C, a `Value` becomes a `Tcl_Obj` of a ztcl type: `typePtr` is the ztcl type, and the internal form holds the `Value`. The `updateStringProc` of the type makes the text from the `Value` only on demand. The `Value` is pinned (`gc.hold`) from the creation of the `Tcl_Obj` until `TclFreeObj` calls the `freeIntRepProc`, which releases the pin.
3. From C to the core, a `Tcl_Obj` of the ztcl type gives its `Value` with no copy. An int, a double, or a list of the C side converts by the rule of the core. A `Tcl_Obj` of each other type gives its text.
4. A change of an unshared `Tcl_Obj` from C, such as `Tcl_SetIntObj`, frees the internal form, and so releases the pin of a ztcl type.
5. In the other direction, a `Value` of the core that holds a `Tcl_Obj` of a type of a package calls `Tcl_IncrRefCount`, and the finalizer of the collector calls `Tcl_DecrRefCount`. A cycle through the two sides is not collected, as in Tcl.
6. The object of the interp result belongs to the interp, which holds one count of it.

Step 2 (ztcl#2294) makes the native path follow rules 2, 3, and 5 (`src/cext/vobj.zig`). The two sides share memory there, so an object crosses as itself: an `Arg` of kind 4 has the address of the `Tcl_Obj`.

- Rule 2: a list goes to C as a list object, a byte array as a byte array, and a tensor as an object of the type "ztcl". A box holds the value and its interp, and `Interp.hold` pins the value until `TclFreeObj` frees the internal form. The text is made only when C asks for it. A list object keeps its box in `rep.two.p2` until C reads its elements (`obj.listRep`). It then makes the element objects, one level at a time, and lets the value go. A package that checks the name "list" of the type, as `_tkinter` does, sees a list, as in Tcl. A byte array does the same with its bytes (`obj.byteRep`). A byte array of C becomes a byte array of ztcl, with one copy (`tests/cext/cxbytes.c`).
- Rule 3: an object that still holds its value gives that value back to ztcl with no copy, also after a trip through a variable or the interp result. An int, a double, and text cross as before: text needs its own bytes in C, with U+0000 as C0 80.
- Rule 5: an object of a type of a package becomes text in the heap, and a table maps the address of the text to the object, with one reference. The same text gives C the same object with its type. A hook of the collector (`gc.weak_hook`) finds each text that a collection frees, and the reference goes at the next crossing, outside the collection.
- When an interp goes, each list object of it makes its elements, and each other object keeps its text and loses its value. The root interp of a heap also lets the objects of packages go.
- Rules 1, 4, and 6 hold as before. `toObj` and `fromObj` of `cext.zig` are now the two ends of the bridge, with no deep copy.

The WebAssembly path keeps the copy: a package there has its own memory.

The cost, measured as for part 1 (a new local cache for each build, one build at a time, the load average beside each time):

- The size of `libtcl9.1.so` (ReleaseFast) went from 68,418,728 to 68,489,968 bytes: +0.10%.
- A Debug build with `-Dcext=true` took 64 s (load 8.9), and the ReleaseFast build of `libztcl` took 563 s (load 7.7). Part 1 gave 96 s and 1,150 s at a higher load, so the times show the load more than the change.
- The suite: 40,230 for the 152 files of 8.6, and 37,514 for the 9.1 suite with the cext runner. No file is below `suite-counts*.tsv`.

### Compute units and traces

A wrapper charges the compute units of the surface of today. A Tcl command charges at the dispatch of the interpreter. A call of the native API of ztk charges one compute unit, as `callWidget` does (ztk `src/abi.zig:225-232`). The core function charges its own work. When the interp has an execution trace or a command trace, the wrapper of the native API makes the words of the call for the trace and calls the trace hooks, as `runWidgetText` does today (ztk `src/abi.zig:231-240`). With no trace, the wrapper makes no words.

### The WebAssembly path

In the WebAssembly path, a C package runs in its own module, and its `Tcl_Obj` records are in the memory of that module. The bridge stays, and it becomes typed. The adapter makes an enum of the functions of the model that a package can call in ztcl, and the bridge has one call, `host.call(op, args)`, with the arguments as `Arg` records. ztcl dispatches the call with an `inline for` over the same enum. The native path uses the same enum and calls the core function directly, with no `Arg`. This call replaces `eval`, `eval_words`, `var_get`, `var_set`, and `interp_op` of `Host` (`src/cext/host.zig:110`) for each operation except `Tcl_Eval` itself.

### Headers and bindings

Comptime does not write files. The C headers of Tcl stay the copies of `packaging/libztcl/include/`, and the adapter checks the slots against their letters. The headers and the Go and Rust packages of the C API of ztcl and of the native API of ztk come from bindgen (ztcl#1924). A build step imports the model, walks it with `@typeInfo`, and writes the model as JSON (`zig-out/api/ztcl.json` today). bindgen renders its templates from that JSON. So the model is the one source of the exports, the headers, and the bindings. ztk's api-gen keeps only the step that writes the model of ztk. The 30,537 lines of `bindings/c/abi/` go: the exports come from `ztkCall` in an `inline for` over the model, with `@export`.

### The cost

- **Compile time.** The adapter makes one small function for each export: about 650 slots at one level, about 1,400 exports of ztk, and about 20 exports of ztcl. A build has one level, so the slots of the other levels are not compiled. Step 1 measures `zig build` and `zig build test-cext` before and after the change. A step that adds more than 5% to the time of a build stops for a review.
- **Binary size.** The count of exported functions stays the same. The conversions are small and the shared parts are one function each. Step 1 measures the size of libztcl. A step that adds more than 2% stops for a review.
- **Debugging.** A generic function has a long name in a backtrace. Each wrapper is exported with its C name, so a backtrace and a debugger show `Tcl_GetIntForIndex`. A step `zig build api-dump` writes the table of each surface: the name, the C signature, and the core function, so a person can read and search the wrappers. A compile error names the slot and the argument.

### Worked example 1: `Tcl_GetIntForIndex`

Today `src/cext/obj.zig:575-640` has its own parser of index words (`parseIndex`), and `src/listcmd.zig:33` has the parser of `lindex`. The two can give different results for the same word.

In the target:

1. `src/listcmd.zig` has `indexOf(word, end, level)` and `indexMessage`. The `index` function of the Tcl commands calls `indexOf`, and `it.fail` gives the message of `indexMessage`.
2. The model has the entry `get_int_for_index`, with `.tcl_c = "Tcl_GetIntForIndex"`.
3. `table.zig` puts `tclSlot(get_int_for_index)` in the slot. The adapter reads the letters `ioozZ` of `slots_9_1.zig:658`: an `int` result, the interp, the object, a `Tcl_Size` end, and a pointer to a `Tcl_Size`. It converts the object to its text, the end to `i64`, and the result of `indexOf` to the `Tcl_Size` of the pointer, with the bounds of Tcl 9 for an index outside the range of `Tcl_Size`. On `error.BadIndex`, it sets the result and the error code `TCL VALUE INDEX` and gives `TCL_ERROR`.
4. The level 8.6 has no such slot, so the adapter is not compiled at 8.6.

The tests of today stay: the test of `obj.zig:642` (the cases of `indexObj.test` of Tcl 9.1), the cext suite runner, and the suite.

### The result of step 1

Step 1 (ztcl#2294) has the first form of the adapter. The names in the code:

- `src/scalar.zig` (core): the rules of integers, doubles, booleans, and index words with no interp, and the message function `message`. `lindex` and the other list commands, `expr`, and `string is` use them.
- `src/model.zig` (core): `Fn(f, .{ .doc, .tcl_c, .errors })`, the entry of a model.
- `src/cext/model.zig`: the entries of the five slots of step 1.
- `src/cext/wrap.zig`: `tclSlot(entry, .{ .keep })`, the adapter.

`tclSlot` covers a core function with one or two arguments of the types `Value`, `isize`, `i64`, `i32`, `bool`, and `f64`, and a result of one of these types. The result goes to a pointer argument at the end. It checks the made function against the letters of its slot. `keep` gives the object the internal form that Tcl gives it after a read from text, because the core function sees only the `Value`.

The adapter cannot yet do these:

- An argument of a struct, a callback, or `*Interp`. (Part 1 of step 2 adds text and enums.)
- A slot with a different form, such as `Tcl_GetBoolFromObj` with its flags and its variable of one, two, or four bytes, and `Tcl_GetLongFromObj`, whose `long` has the size of the platform. These stay written by hand and call the core functions.
- The C types from the letters of the slot. The adapter makes the C types from the core types and checks them against the letters. `requireSizes` of `src/cext/abi.zig` still checks the slots that are written by hand.
- A form of `Message` with an argument other than the text of the first object.

The cost of step 1 at the level 9.1:

- The size of `libtcl9.1.so` (ReleaseFast) went from 68,231,896 to 68,300,504 bytes: +0.10%.
- The time of a Debug build with `-Dcext=true` and a new local cache has no clean measure yet. On the shared host, two pairs of builds gave 100 s before and 110 s after, then 159 s before and 293 s after. The load of other builds changes the time more than the change does. The adapter makes five small functions, so a measure on a quiet host is the next check.
- Lines: the existing files lost 375 lines and got 61. The new files have 514 lines: `scalar.zig` 308 (with 52 lines of tests), `wrap.zig` 147, `model.zig` 21, `cext/model.zig` 38.

### The result of step 2, part 1

The first PR of step 2 (ztcl#2294) gives `tclSlot` more forms, and moves the copies of core rules out of `src/cext/`:

- A core function with no error gives a slot with no interp, whose C result is the result of the function, such as `int Tcl_UniCharIsAlpha(int ch)`.
- A `[]const u8` argument is a `const char *`. With the option `len`, it is a pointer and a `Tcl_Size`, and -1 is the text up to the NUL byte.
- A `u21` is a character: an `int` argument, and a `Tcl_UniChar` result. Tcl 8.6 keeps 16 bits. Tcl 9 gives U+FFFD for an `int` that is no code point.
- An enum is an `int`. The enum is `enum(c_int)` with `_`, so each `int` is a value of the enum.
- The adapter takes up to four C arguments, and the message of an error gets the text of the first argument, an object or text.

The slots that are now plain wrappers: the 11 character classes and the 3 case maps of `Tcl_UniChar*` on `ucd.zig`, `Tcl_StringMatch` and `Tcl_StringCaseMatch` on the glob match of `string match`, and `Tcl_NumUtfChars`. `ucd.zig` has the one encoder of UTF-8 (`encode`) and of the modified UTF-8 of Tcl (`encodeTcl`, U+0000 as C0 80). `strings.zig`, `convert9.zig`, `encoding.zig`, and `enc.zig` each had a copy. The decoder of `strings.zig` uses `ucd.next`, and the decoder of `convert9.zig` uses the decoders of the standard library. `tools/cext/coverage.tcl` counts a slot of `tclSlot` as done.

The two rules that stayed in `src/cext/` are in the core now. The 8.6 conversions of `encoding.zig` use the decoders of `convert9.zig` at each level (57dc9f1a), and `obj.charCount` uses `stringcmd.charCountTcl`, which counts each byte that starts no whole sequence as one character, as Tcl does (e75e2ad9).

At the levels 9.0 and 9.1, the case maps of a character above U+FFFF now give the whole code point, as in Tcl 9. Before, they gave the low 16 bits.

The cost, at the level 9.1, measured on the shared host with a new local cache for each build (`ZIG_LOCAL_CACHE_DIR`), one build at a time through the build slots, and the load average of the host beside each time:

- The size of `libtcl9.1.so` (ReleaseFast) went from 68,425,736 to 68,418,728 bytes: -0.01%.
- A Debug build with `-Dcext=true` took 66 s before (load 12.3) and 96 s after (load 13.5). The ReleaseFast build of `libztcl` took 819 s before (load 13.2) and 1,150 s after (load 18.2). The load of the other builds on the host changes the time more than the change does, so these times give no clean measure.

### The result of step 10

`src/tclcommand.zig` has the first form of `tclCommand(entry)` (ztcl#2301). It reads the parameters of the core function and parses the words of the command with the core rules:

- `*Interp` first gives the interp. `Value` is the word, and `[]const u8` is its text.
- An integer type takes an integer word. A value outside the type gives the error "integer value too large to represent".
- `f64` takes a floating-point word, and `bool` takes a boolean word, as `Tcl_GetBooleanFromObj` reads it.
- An enum takes a name of the enum or a unique prefix of one, with the message of `Tcl_GetIndexFromObj`. The rule of the prefix is `scalar.pick`, and the list of the message is `scalar.appendNames`.
- A struct as the last parameter takes `-name value` pairs, one for each `?T` field.

The `args` of the model entry name the words of the usage message, and `tcl` gives the words of the command. The result converts back: void, `Value`, text, a slice of text as a list, an integer, `f64`, `bool`, and an enum as its name. An error goes through the `errors` function of the entry, or else it must be an error of the interp.

`ztcl::speech families` and `ztcl::speech::_digest` are the first commands from typed functions. The other commands of `ztcl::speech` are commands of a handle, and they need a parameter of a handle type. The adapter cannot yet do these: a callback, a handle of a command such as a model, and a variable count of words.

### The result of step 11, part 1

The first part of step 11 (ztcl#2302) makes the exports of the C API of ztcl with the adapter `cApi` (`src/capi.zig`):

- `core` has one typed Zig function for each entry of the model `src/api/ztcl.zig`, with the name of the entry. A function takes `*Handle`, `[]const u8`, `Output`, `Command`, `u64`, or `usize`, and gives `void`, a value, a `[:0]const u8` text, or an error union.
- `cApi(entry)` makes the C function: a text is a pointer and a length, an `Output` or a `Command` is a function and its context, a `bool` is an `int`, and a text result gives its length through a pointer for the kind `text`. An error gives the code of the fail "out of memory" for `error.OutOfMemory`, else the code of the first other fail of the entry. `new` gives null on an error.
- The check of the old `checkExport` is now in the adapter: it compares the C types that it makes with the types of the model.
- `src/capi.zig` has no hand-written export. The header, the Go package, and the Rust crate have no change.
- `zig build api-dump` writes `zig-out/api/ztcl-capi.tsv`: the surface, the name, the C signature, and the core function of each export. `zig build test-capi` runs the tests of `src/capi.zig`.

### The result of step 11, part 2

The second part of step 11 (ztcl#2302) gives `ztcl::speech` a model and the adapter `cApi`, and puts the other surfaces in the dump:

- `src/api/speech.zig` is the model of the C API of `ztcl::speech`: the status codes with their texts, the four structs with their fields, and one entry for each function, with its parameters, its out parameters, and its result. bindgen (ztcl#1924) reads it.
- `src/speech/capi.zig` has one typed function in `core` for each entry, and `cApi` makes each export `ztcl_speech_NAME`. A handle is `*Model` or `*Stream`, bytes are `[]const u8`, samples are `[]const f32`, and a list of the library to free is `[]u8` or `[]Segment`. A result `*Model`, `*Stream`, `[]u8`, `[]Segment`, or `?StreamResult` goes to the out parameters at the end. A null handle, a null out pointer, or a null list with a count gives `bad_argument`, or the zero of a result with no status. A Zig error gives its status code.
- The status texts come from the model, and a comptime check compares the codes of the enum `Status` with the model.
- A behavior change: `ztcl_speech_transcribe`, `ztcl_speech_segments`, and `ztcl_speech_words` give `bad_argument` for null samples with a count above 0. Before, they read no samples.
- The header `bindings/c/ztcl/speech.h`, the Go package, and the Rust crate have no change. The ABI has no change.
- The dump has the rows `speech`, `tclslot` (each slot of `src/cext/model.zig` at the level of `-Dtcl-api`), and `tclcommand` (each entry of `entries` of `src/speech/cmd.zig`, with its usage). The core function shows as a Zig signature, with `!` for an error set.
- An entry of the model can have `tcl_c_len`: each text argument of the slot is a pointer and a `Tcl_Size`. `tclSlot` takes it as the default of `len`.

### The result of step 8

Step 8 (ztcl#2299) puts the namespace slots of `src/cext/namespaces.zig` on the typed call `host.call`, with no script:

- `src/ns.zig` has typed functions for the slots: `findSpace`, `createSpace`, `deleteSpaces`, `exportIn`, `importIn`, `forgetIn`, `unknownIn`, `ensembleExists`, `ensembleCreate`, `ensembleGet`, and `ensembleSet`. The subcommands `delete`, `export`, `import`, `forget`, and `unknown` of `namespace` call the same bodies, so the command and the slots have one implementation.
- A function of a namespace makes that namespace the current one for the call. It pushes no frame, as the slot of Tcl has none.
- The new operations of `host.call` are `ns_find` (25) to `ens_set` (36) of `host.Op`. The native path and the WebAssembly path both use them.
- `namespaces.zig` builds no words of `::namespace` and evaluates no script. Before, it had 40 such places.

### The result of step 4

Step 4 (ztcl#2297) puts the channels of ztcl that a C package uses on the typed call `host.call`, with no script:

- `src/chan.zig` has typed functions for the slots: `slotRead`, `slotWrite`, `slotClose`, `slotGets`, `slotFlush`, `slotSeek`, `slotTell`, `slotEof`, `slotBlocked`, `slotPending`, `slotConfigure`, `slotState`, and `slotPipe`. Each one runs the code of its command. `gets` and the typed `slotGets` share `readLine`.
- The new operations of `host.call` are `chan_read` (37) to `chan_socket` (52) of `host.Op`. `chan_open` and `chan_socket` call the native command `open` or `socket` of the interp with the words, as the eval did.
- An operation fails with "invalid command name" when the interp has no such command, as the eval did in an interp with no channels.
- A build with no channel layer, such as the WebAssembly library, calls the native command of the interp with the words in place of the typed functions, so `puts` to the stdout of the embedder still works.
- `src/cext/chan.zig` evaluates no script text for a channel of ztcl. Before, it had 22 such places.

### The result of step 6, part 1

The first part of step 6 (ztcl#2298) adds the command value, and puts the variable traces of C on it:

- A command value is an `interp.Command` with a native target and no name in a namespace. `interp.callTarget` runs it with no lookup: the call site that the target gets has the command resolved for the current epoch, so `cmdC` and `pkgCommand` find their C command with no name.
- A variable trace can have a command value as its target (`trace.addTarget`, `trace.removeTarget`). The trace calls the target with the words of the operation, and no script runs. `trace info` does not list such a trace, as Tcl does not list a trace of C.
- `Tcl_TraceVar2` makes a C command with no name in ztcl (`host.anonCommand`), and the typed call `var_trace` of the bridge adds the trace. `H.target` and `H.isTarget` of the native and the WebAssembly paths make and find the command value of a C command. The hidden commands `::tcl::cext::traceN` are gone.

Part 2 puts the command traces and the execution traces of C on the command value: the typed calls `cmd_trace` (`trace.addCommandTarget`) and `exec_target` (`trace.addExecTarget`). A hook with a target calls it with no lookup by name, and a compact copies the command value of each hook. The hidden commands `::tcl::cext::ctraceN` and `etraceN` are gone.

### Worked example 2: `pack` in ztk with no Tcl words

Today `ztk_pack` builds the words `pack configure PATH -side left ...`, and `pack.command` (ztk `src/pack.zig:305`) parses them again.

In the target:

1. ztk `src/pack.zig` has `configure(w: *Widget, opts: types.Pack) Error!void`. `types.Pack` is the struct of `?T` fields of the options of today.
2. The Tcl command `pack configure` is `tclCommand` over that function: the adapter parses the path word to `*Widget` and the `-side left` pairs to the fields of `types.Pack`, with the core rules of words and booleans.
3. The model entry has `.f = pack.configure` in place of `.head = &.{ "pack", "configure" }`. `ztkCall` makes `ztk_pack(ui, h, opts)`: the handle goes to `*Widget` through `Ui.widget`, and the C struct goes to `types.Pack`.
4. The Go and Rust methods stay the same, because the model gives the same JSON.

The tests of today stay: tests/libztk, the parity check (`tools/api-parity.tcl`), the Tk suite, and the api-gen outputs, which must show no change of the headers.

## The core functions to make reusable first

Each item is a function that the core has today only inside a command, or only with an interp for its errors:

- The rules of words: `index` (`src/listcmd.zig:33`), the booleans (`src/expr.zig:519`), the numbers, and the list and dict text forms. They become functions with no interp and a `message` function.
- The parser: `src/parse.zig` and `src/expr.zig` keep the byte range of each word, each part, and each node, so the cext layer can make the `Tcl_Token` array of Tcl from them.
- The channels: `src/chan.zig` gets a driver interface, so a `Tcl_ChannelType` of a package is a driver of the core layer. The core layer gets typed read, write, and configure functions for a channel.
- The namespaces and the interp tree: typed functions for the work of the `namespace` and `interp` commands: create, delete, find, export, import, ensembles, children, aliases, and hidden commands.
- The variables: unset and upvar as functions, and variable traces with a native callback.
- The traces: command traces and execution traces with a native callback (`trace.addExecHook` has a part of this).
- A command value with a native target and no name in a namespace, for the callbacks of ztk and the traces of C.
- The regular expressions: compile and match as functions of the engine.
- The event loop: an event source interface in `src/event.zig` for `Tcl_CreateEventSource` and for the loop of ztk.
- In ztk: typed functions for `pack`, `grid`, `place`, `wm`, `winfo`, `focus`, `clipboard`, `bind`, `event`, and `ztk::style`, which the Tcl commands then call.

## The safety net

Each step keeps all counts. These checks run before each merge:

- `zig build test`, `zig build test-cext`, and `tests/cext`.
- `tools/cext/check.tcl` and `tools/cext/wasm-check.tcl` against tclsh.
- The cext suite runner on the Tcl 9.1 suite: no file loses a pass.
- The Tcl suite: 20,905 for the 37 core files and 38,827 for all 152 files.
- In ztk: tests/libztk, the Tk suite counts, `tools/api-parity.tcl`, and `zig build bindings` with no change of the headers and the Go and Rust files.
- `zig build bindgen` in ztcl.

## The plan

Each step is one PR that keeps all counts. The steps are in the order of their value. Estimates are in hours.

| Step | Repo | Issue | Estimate | Change |
|---:|---|---|---:|---|
| 1 | ztcl | ztcl#2294 | 6 | The adapter for the Tcl C slots of 8.6, 9.0, and 9.1. The rules of indexes, booleans, numbers, and list text in the core. The copies of `obj.zig` go. |
| 2 | ztk | [ztk#2245](https://github.com/beetlebugorg/ztk/issues/2245) | 3 | libztk: `Tk_CreateWindow` through `widget.make`. `ZTK_SCRIPT` and `flush` with no script text. The group `last` goes. |
| 3 | ztcl | ztcl#2296 | 6 | The typed bridge `host.call(op, args)` for the native and the WebAssembly paths. Variable get, set, unset, and upvar on it. |
| 4 | ztcl | ztcl#2297 | 5 | The channels of ztcl in `chan.zig` through the core channel functions, with no script for each operation. |
| 5 | ztk | [ztk#2246](https://github.com/beetlebugorg/ztk/issues/2246) | 8 | The adapter `ztkCall` and typed functions for `pack`, `grid`, and `place`. The Tcl commands and the native API call them. |
| 6 | ztcl | ztcl#2298 | 6 | A command value with a native target. The variable, command, and execution traces of C on it, with no hidden `::tcl::cext::*` commands. |
| 7 | ztk | [ztk#2247](https://github.com/beetlebugorg/ztk/issues/2247) | 6 | The callbacks of the native API on the command value of step 6, with no `::ztk::abi::cbN` commands. |
| 8 | ztcl | ztcl#2299 | 5 | The namespace slots on typed core functions. |
| 9 | ztcl | ztcl#2300 | 6 | The interp tree and the command tokens on the typed bridge. |
| 10 | ztcl | ztcl#2301 | 6 | The adapter `tclCommand`: the parse of arguments from a typed function. `ztcl::speech` first. |
| 11 | ztcl | ztcl#2302 | 8 | The model of the C API of ztcl and of `ztcl::speech` from typed functions with `cApi`, bindgen on it, and `zig build api-dump`. |
| 12 | ztk | [ztk#2248](https://github.com/beetlebugorg/ztk/issues/2248) | 8 | The exports of the native API of ztk from the model with `ztkCall` and `@export`. `bindings/c/abi/` goes, and api-gen keeps only the model. |
| 13 | ztcl | ztcl#2303 | 4 | The encoding slots of 8.6 on `enc.zig`, as `convert9.zig` does at 9.x. The encodings of a package go in `encoding names`. |
| 14 | ztcl | ztcl#2304 | 4 | The regular expression slots on the functions of the engine. |
| 15 | ztcl | ztcl#2305 | 10 | `Tcl_ParseCommand` and the parse slots of words from the core parser with byte ranges. |
| 16 | ztcl | ztcl#2306 | 8 | `Tcl_ParseExpr` from the tree of `expr.zig`. `scanNumber` and `findElement` go. |
| 17 | ztcl | ztcl#2307 | 12 | The channel types of a package as drivers of `src/chan.zig`. The second generic channel layer goes. |
| 18 | ztcl | ztcl#2308 | 5 | An event source interface in `src/event.zig`. `notify.zig` on it. |
| 19 | ztk | [ztk#2249](https://github.com/beetlebugorg/ztk/issues/2249) | 8 | Typed functions for `wm`, `winfo`, `focus`, and `clipboard`. |
| 20 | ztk | [ztk#2250](https://github.com/beetlebugorg/ztk/issues/2250) | 10 | Typed functions for `bind`, `event`, `ztk::style`, and the other calls. `Ui.run`, `Ui.runText`, and `abi_fast.zig` go. |
| 21 | ztk | [ztk#2251](https://github.com/beetlebugorg/ztk/issues/2251) | 4 | The loop of ztk as an event source of step 18. |

The total is 138 hours.

State of step 15 (ztcl#2305): the scanner of the parser is `src/scan.zig`, generic over its output, with no import of the interpreter. `src/parse.zig` gives it the builder of the compiled form. `src/cext/parse.zig` gives it a builder of empty types and a comptime token mode, which makes the tokens of `Tcl_ParseVarName`, `Tcl_ParseQuotedString`, `Tcl_ParseBraces`, and the bare words. The loop of `Tcl_ParseCommand` is `parseCommandTokens` of the scanner: the comments, the words, and the end of a command come from the same code as the compiled form. A command token of `Tcl_EvalTokensStandard` runs its compiled form from the text cache of the interp. The tokens of `Tcl_ParseExpr` are step 16 (ztcl#2306).

State of step 16 (ztcl#2306): `Tcl_ParseExpr` uses the operator precedence parser of the core, `parse` of `src/expr_diag.zig`, which also gives the syntax errors of `expr`. It gives the operator nodes with their links and the words with parts with their byte ranges. `src/cext/parse.zig` keeps the C side: the tokens of each word, and `convertTree`, which writes the `Tcl_Token` array. The message, the error code, and the errorInfo line of an error are the ones of `expr`. The evaluator of `expr` still parses with `ExprParser` of `expr.zig`; one parser for both is a later step.

State of step 17 (ztcl#2307): `src/chan.zig` has `Driver`, the methods of a channel with no descriptor, and a reflected channel of `chan create` is one driver. In the native path, each layer of a channel of a C package is another driver (`src/cext/cdrv.zig`): a channel of ztcl whose filter and driver call the procs of the `Tcl_ChannelType`. The slots of `src/cext/chan.zig` go to that channel, so a script and C code share one set of buffers, and the second path of the channel commands for C packages is gone from `src/chan.zig`. The WebAssembly library (wasm32-freestanding) has no channels of ztcl, so there `src/cext/chan.zig` stays the whole channel layer; channels of ztcl in that build are a later issue.
