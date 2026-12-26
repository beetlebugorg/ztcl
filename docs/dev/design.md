# Design

ztcl uses the Zig standard library and libghostty-vt (the module `ztcl::vt`, [references](../references/ghostty.md)). [References](../references/tcl.md) lists the sources that it follows.

## The files

| File in `src/` | What it has |
|---|---|
| `ztcl.zig` | The root of the module. |
| `value.zig` | The values, the number forms, and the list form. |
| `interp.zig` | The parser, the parsed form, the frames, and the general evaluator. |
| `vm.zig` | The bytecode: the compiler and the instruction loop. |
| `expr.zig` | The expression language: the parser and the evaluator. |
| `cmds.zig` | The core commands. |
| `format.zig` | The `format` command. |
| `dict.zig` | The `dict` command and its hash table. |
| `bigint.zig` | Integers above 64 bits. |
| `compact.zig` | The reset that keeps the commands. |
| `more.zig` | `lset`, `lsort`, `binary`, and `scan`. |
| `regex.zig`, `regex_cmds.zig` | The regular expressions: the matcher, and the commands `regexp` and `regsub`. |
| `ns.zig` | The `namespace` command, ensembles, and the unknown handler. |
| `nsindex.zig` | The index of the members of each namespace, for the fast `namespace delete`. |
| `nsended.zig` | The namespaces that end while a script runs in them. |
| `mathns.zig` | The commands of `tcl::mathop` and `tcl::mathfunc`. |
| `extra.zig` | `array`, `case`, `tcl::prefix`, and the word boundary procs. |
| `trace.zig` | The `trace` command and the traced cell form. |
| `coro.zig` | `coroutine`, `yield`, `yieldto`, and `tailcall`. |
| `clock.zig` | The optional `clock` command and a small `msgcat`. |
| `fsroot.zig` | The root folder jail of `file` and channels. |
| `fsroot_windows.zig` | The Windows form of that jail. |
| `chan.zig` | The optional channel commands and `source`. |
| `sys.zig` | The platform interface of channels, the event loop, and `socket`. |
| `sys_windows.zig` | The Windows form of that interface, with Winsock. |
| `event.zig` | The optional event loop: `after`, `vwait`, `update`, and `fileevent`. |
| `sock.zig` | The optional `socket` command and its network policy. |
| `enc.zig` | The `encoding` command of the channel capability. |
| `oo.zig` | TclOO: classes, objects, methods, `next`, mixins, and filters. |
| `proc.zig` | The optional `exec`, `pid`, and command pipelines. |
| `filecmd.zig` | The optional `file`, `glob`, `cd`, and `pwd`. |
| `filesync.zig` | The optional `ztcl::file sync` of a file channel or a folder. |
| `pkg.zig` | The `package` command: the full form of the capability `package`, and the small form of the built-in modules. |
| `modules.zig` | The table of built-in modules and their install. |
| `hello.zig` | The test modules `ztcl::hello` and `ztcl::hellonet`. |
| `child.zig` | The optional `interp` command. |
| `thread.zig` | The core of threads: the group, the workers, the messages and their neutral form, the group allocator and its totals, the count limit of each isolation level, the waits, and the stop flag. |
| `limitflags.zig` | The limit flags of threads and their help lines, for the `ztcl` program, `ztk`, and each other program that embeds ztcl (ztcl#1269). A count limit has a high default for each level, and the heap of all threads has `total_mem`, so a script that makes threads in a loop gets an error and the host keeps running (ztcl#1270). |
| `threadcmd.zig` | The `thread::*` commands of the capability `thread`. |
| `tsv.zig` | The shared variables of `tsv::*`. |
| `tsync.zig` | `thread::mutex`, `thread::rwmutex`, `thread::cond`, and `thread::eval`. |
| `tpool.zig` | The thread pools of `tpool::*`. |
| `tchan.zig` | `thread::transfer`, `thread::detach`, and `thread::attach`. |
| `thread_tests.zig` | The unit tests of threads, the teardown of a host with threads included. |
| `ucd.zig` | A small model of Unicode classes and case maps. |
| `noise.zig` | The gradient noise of `noise3`. |
| `point.zig` | The point procs: the check, the vector program, and both paths. |
| `jit.zig` | The JIT: the state, the options, the compile at a call count, and the entry of machine code. |
| `jit/mem.zig` | The executable region: no page is writable and executable at once. |
| `jit/x64.zig` | The x86-64 assembler. `jit/x64_golden.zig` has the bytes of `zig cc` for each form. |
| `jit/layout.zig` | The layout probe: the offsets and tag numbers that machine code reads. |
| `jit/verify.zig` | The bytecode verifier and the static stack depths. |
| `jit/helpers.zig` | The helper table: one C-callable wrapper for each instruction function of `vm.zig`. |
| `jit/abi.zig`, `jit/tier1.zig`, `jit/tier1_x64.zig` | The registers, the driver, and the templates of tier 1. |
| `jit/tests.zig` | The tests of the JIT. |
| `main.zig` | The `ztcl` program. |
| `tests.zig` | The list of the files with unit tests. |
| `wasm.zig` | The WebAssembly interface. |
| `cext/cext.zig` | The capability `cext` of `-Dcext`: the shadow `Tcl_Interp` of C packages, `load`, and the call into C. |
| `cext/stubs.zig`, `cext/slots.zig` | The four stubs tables of Tcl 8.6, built at compile time from the slot list and the group files. |
| `cext/mem.zig`, `cext/pkgs.zig` | The group files of the memory slots and the package slots. |

## Values

A value is a tagged union: an integer (64 bits), a double, a string, a list, a tensor, or a byte array.

- A script cannot see the tag. Each kind has one exact string form, and `toStr` makes the string only on demand.
- A literal keeps its text. `0x10` stays the string `0x10` until a command reads it as a number. A literal that is a canonical decimal integer becomes an int at parse time, because its string form is the same text. In 9.1, the bytecode compiler pushes a literal word as a double when its text is what the double prints as, with the rule of `shimmer`. 8.6 keeps the text, because `tcl_precision` can change what a double prints as.
- A computed number is an int or a double. A double prints with the shortest digits that read back to the same double, as Tcl 8.6 does.
- A list is a view of the first `len` elements of a shared buffer. `lappend` writes after the view when the view ends at the used part of the buffer, so an append is amortized constant time. Other views of the buffer stay correct.
- A dict is a list of keys and values in insert order. A list object can have a mark that says its pairs are a valid dict, so a read does not check the keys again. A shorter view of even length of a marked buffer is also a valid dict.
- A dict with 16 or more keys has a hash table with open addressing and linear probing. The table maps the hash of the string form of a key to its position. A new key goes after the view when the view ends at the used part of the buffer, so a new key is amortized O(1). An older view stays the same value, because a lookup ignores positions past its end. A write to an existing key of a shared dict copies the buffer.
- A big integer of up to 1,024 bits is a string with canonical decimal text. A longer result keeps its binary form (`value.Bigint`), and its text is made at the first read. An integer that fits in 64 bits is always an `int`. The integer operators check for overflow and call `bigint.zig` only on an overflow. The decimal text comes from repeated division of the limbs by 10^19, with a multiply by the reciprocal in place of a hardware divide. The parse of decimal text multiplies the limbs by 10^19 and adds 19 digits at each step.
- `llength` and `lindex` keep the parse of a string in a table with 16 places. A string of at least 32 bytes goes in the table at its second read at the same address. An entry has a private copy of the text. The first hit after a collection compares the string with that copy. Between two collections no block is freed, so a hit with the same address and length needs no compare. A collection also clears the table.
- A new list is one block: the list object, then its buffer.
- A tensor (`tensor/value.zig`) has a dtype (f32, f64, or i32), a shape of at most 8 dimensions, and its elements in a heap block with an alignment of 4, so a scan of the collector does not read them. A tensor never changes after the command that makes it, so a copy is a copy of the pointer. Its string form is the list `tensor DTYPE SHAPE VALUES`, and it reads back to the same bits. The first `toStr` with the heap of the interpreter keeps the text in the tensor. A `toStr` with another allocator, such as an arena of one request, makes a text that the tensor does not keep. A computed NaN is the plain NaN. `asList` gives the four elements as views of that text. A thread copy, the protocol of an isolated thread, and `compact` copy the dtype, the shape, and the bytes. `compact` makes one copy of each tensor and of each block of elements, so the views of `reshape` stay shared. The commands are in `ztcl::tensor` (`tensor/cmd.zig`).
- A byte array (`value.Bytes`) is the form of binary data, as the byte array of Tcl: raw bytes, one character from U+0000 to U+00FF for each byte. `binary format`, `binary decode`, `binary scan` with `a`, `encoding convertto`, `read` of a channel with `-translation binary`, `string range`, `string repeat`, and `string cat` of byte arrays make one, and `append` of byte arrays to a byte array or to an empty variable writes after the bytes, as for a string. `binary encode` gives a byte array that is also its own string form, because its text is ASCII. The bytes do not change after the value is made, so a copy is a copy of the pointer, and a slice can use the same block. The bytes are in a block with an alignment of 1, so a scan of the collector does not read them. The string form is made at the first `toStr` with the heap of the interpreter and is kept, as for a tensor. Bytes with no byte of 0x80 or more are their own string form, with no copy. `binary`, `encoding convertfrom`, and `puts` to a binary channel read the bytes with no conversion. `string length`, `string index`, `string range`, the compares, and `eq` work on the bytes. The compute units of a command do not depend on the form: `string repeat` counts the bytes of the string form.
- A `read` to the end of a file in binary mode gives the read buffer to the byte array, so the data is read once into its block and not copied.
- `append` writes after the string when the string ends at the used part of its buffer. Other views of the buffer stay correct, because their bytes do not change.

## The parser and the compiled form

The parser follows the 12 rules of the Tcl language. It reads a script once and makes a `Script`:

- A `Script` is a list of commands.
- A command is a list of words, the line, and the source text (for the error trace).
- A word is a literal value, one substitution, or a sequence of parts. A part is a literal text, a variable (with the parts of an array index), or a nested script.

Each word of a command has a cache slot. A command such as `while` asks the interpreter for the compiled script or the compiled expression of an argument. If the argument is a literal word, the result stays in the slot. A loop body, a proc body, and a braced `expr` are parsed one time.

A script text that is not a literal word, such as an event script or the joined words of `eval`, goes to the text cache of the interpreter. The key is the text: a hash and a compare of the bytes. A text that comes again at another address gets the same `Script`, so its sub-scripts and their bytecode are used again. The cache has 32 entries and at most 256 KiB of text, and a text longer than 64 KiB does not go in it. A clock chooses the entry to replace. Each entry has a copy of the text in the heap, so the memory limit counts it. The entries are in the interpreter, so a collection marks them as roots. `compact` and `reset` empty the cache. A cached script keeps no state of one run: each command site checks the epoch and the namespace, as below.

A command site also keeps the command that its name gave. The interpreter has an epoch number that changes when a command is added, renamed, or deleted. The site looks the name up again when the epoch differs.

### The caches of a call

- A command site keeps the command of a name word that is not a literal, such as `$obj`. The entry is valid for the same epoch, the same namespace, and a name string at the same address with the same length. The site holds the string, so its address cannot name another string. `objCmd` and `myCmd` read their own `Command` from the site.
- A TclOO object keeps its last four call chains. A number in the OO state changes at each definition, object creation, object end, and copy, and an entry is valid only for that number. A call from a filter of the object does not use the cache. An entry also keeps the export state of the method, so a call of the object command does not reach a private method that `my` called before.
- `::oo::Link`, at the start of a method with declared variables, keeps the global cell of each name in the object. The cache is used only when the current namespace is the namespace of the object. An entry of the global frame is never removed, so the cell of a name stays the same.

### The table of caches

Each cache, what keeps an entry valid, and the check of a build with `-Dcheck-caches` (method 2 of [fast-path-proofs.md](fast-path-proofs.md)). The check computes the value again at each hit, and a difference stops the run with the name of the cache. A row with no check is the next work of method 2.

| Cache | Valid while | The check of `-Dcheck-caches` |
| --- | --- | --- |
| The command of a site with a literal name (`Cmd.resolved`) | the same epoch and namespace | a fresh `findCommand` in `resolve`, `siteCommand`, and `opInvokeCached` of the JIT |
| The command of a dynamic name (`Cmd.dyn`) | the same epoch and namespace, and a name string at the same address with the same length | a fresh `findCommand` in `resolve` and `siteCommand` |
| The direct form of a site (`Cmd.fast`) | the same epoch and namespace, and no variable trace when the form was chosen | a fresh `findCommand`, and a fresh `cmds.classify`, in `evalCmd` |
| The inline forms of the bytecode (`safe_epoch`) | each inlined name is the core command, with no variable trace, no strict `exec`, and no command of the same name in the current namespace or its path | `guardJumps` checks the condition of `recheck` again with no epoch |
| A slot hint | the name of the slot is the name of the reference | — (each use compares the name) |
| The cache slot of a word, and the text cache of scripts | the text of the word | — |
| The TclOO call chains, and the cells of `::oo::Link` | the number of the OO state, and the namespace of the object | — |
| The `lambda_cache`, the internal forms of a value, and the `Code` of a proc | the text of the value | — |

### The direct forms and the slot hints

The general path uses these steps for a command that is not in bytecode:

- A direct form. When a command site with a literal name gives `set`, `incr`, `expr`, or `if`, the site keeps a tag (`Fast`). `evalCmd` then reads the literal words of the site directly. It makes no word stack, no string of the variable name, and no call of the command function. The tag is valid for the same epoch and the same namespace, so a `rename` of `set` still works.
- A slot hint. Each variable reference (`$x` in a word or in an expression, and the name of a direct `set` or `incr`) keeps the slot of the name in the frame at the last use. The reader checks the name of that slot, and searches the frame only when the name differs. A proc makes its variables in the same order on each call, so the hint is correct almost each time.
- An integer operand. A binary operator of `expr` reads an integer constant or an integer variable from its cell. It makes no copy of the value. The copy of a 32-byte value through a small temporary cost about 12 cycles for each operand before.

A string that is not a literal word (for example the argument of `eval`) uses a table from the address and length of the string to the compiled form. A string does not change while it lives, so the address and the length name the text. A collection clears the table, because the address of a freed string can come back for another string.

## The bytecode

`vm.zig` compiles a parsed script to a flat list of instructions. An instruction has 16 bytes: the operation, a small operand `x`, and three numbers `a`, `b`, and `c`. `run` executes the list on a small stack of values. A labeled switch dispatches the next instruction from the end of most handlers, so each handler has its own indirect branch.

What compiles:

- A proc body compiles at the first call. Each plain local name has a slot: its index in `Frame.vars`. The parameters come first. The call makes the other cells with no value.
- A script outside a proc compiles at its second run. Its variables use names, each with a hint, because the frame is not known.
- Each command with a literal name and a known form runs inline: `set`, `incr`, `append`, `lappend`, `expr`, `if`, `while`, `for`, `foreach` and `lmap` with literal variable lists and a literal body (one list, or up to 64 lists), `return`, `break`, `continue`, `dict incr`, `dict set`, `llength`, `lindex` with up to 16 indexes, `string length`, `string index`, `lassign` with 1 to 8 literal plain names, `lset` with 1 to 8 index words in a proc body, `global` with literal plain names in a proc body, and `switch` with literal patterns and bodies (see below).
- A braced expression becomes stack instructions with an integer fast path. The functions and the array elements use the tree of `expr.zig`.
- All other commands push their words and use `invoke`. A word with `{*}` uses the general path.

The instructions:

| Group | Instructions |
|---|---|
| Stack | `push`, `push_empty`, `pop`, `concat` |
| Reads | `access`, `lindex_multi`, `lindex_slots`, `lassign`, `lassign_drop` |
| Variables | `load`, `store`, `store_pop`, `incr`, `incr_drop`, `incr_value`, `append`, `lappend`, `dict_update`, `dict_update_drop`, `lset`, `lset_drop`, `lsplice`, `lsplice_drop`, `list_shimmer`, `store_elem`, `var_exists`, `global_link` |
| Operators | `binary`, `unary`, `to_bool`, `number_form`, `bin_vv`, `bin_vi` |
| Control | `guard`, `step`, `guard_n`, `jump`, `jump_false`, `jump_true`, `jf_vv`, `jf_vi`, `str_eq_jump`, `foreach_init`, `foreach_next`, `foreach_init_lists`, `foreach_next_lists`, `ret` |
| General path | `invoke`, `eval_cmd`, `word`, `node` |

`switch` compiles for `switch ?-exact? ?--? string {pattern body ...}` and for the same form with the patterns and the bodies as separate literal words. Each pattern and each body is a literal. Without `--`, the string is a literal that does not start with a minus sign, because the general command reads such a value as an option. `str_eq_jump` compares the string form of the top of the stack with a pattern and jumps to the body, and an integer needs no string. A body of `-` falls through to the next body. A last pattern `default` takes each string. The other options and each other form use the general command. The guard of the form uses one compute unit.

A cell that holds the canonical text of an integer gets the integer when a compare or an operator reads it (`shimmer`). The string form does not change. A loop bound that comes from `argv` then needs no parse in each pass. When the cell got its text from the last pass of a `foreach` with one variable, and the list item still has the same text, the item gets the number too (`Interp.loop_item`, #287). A second loop over the list then needs no parse. The text is canonical, so each view of the list keeps the same string form. The templates of the JIT do not set `loop_item` yet, so this helps the interpreter and the WebAssembly build.

`foreach` and `lmap` with two or more lists use `foreach_init_lists` and `foreach_next_lists`. The init makes each list value a list and pushes one list of the lists and the pass 0, so the state has the same two places as with one list. The lists share their items with the values of the words. The table of `foreach_next_lists` has the count of lists, then for each list its count of variables and their slots. Each pass with an item left in one of the lists uses one compute unit, as the general command does, and writes the variables in the order of the command. An error of a write or of the body gets the context lines of the general command. The JIT calls the helper of each instruction. In tier 2, the slots of `foreach_next_lists` keep their kinds, and a check of each slot after the call exits to tier 1 on another kind.

`lindex` with two or more indexes is `lindex_slots` when the list is a plain variable and each index is a plain variable or a literal: the instruction reads the cells in the order of the words, and a list in an owned cell stays owned. Each other form pushes its words for `lindex_multi`. Both walk the items with no copy while each index is an integer inside its list, and run `cmds.cmdLindex` from the start for each other case.

`lassign` writes each item to a slot with the store rules of `foreach_next` and pushes the list of the items that are left. `lassign_drop` pushes nothing. `lset` and `lset_drop` with one index word call `more.lsetOwned`, and with more index words `more.lsetOwnedPath`, as the general command does: the first call on a cell copies the list and the cell owns the copy, and each later call writes in place. An index outside the list, a cell that is not plain, or an error goes to the general command. A result that the script uses ends the ownership.

`lsplice` is `set x [lreplace $x ...]` or `set x [linsert $x ...]`, also with `[K $x [set x {}]]` in place of `$x` (#1657). In Tcl the list has no other holder there, and the command changes it in place; ztcl has no reference counts, so the cell owns the list, as for `lset`, and the op changes its buffer in place: the items after the part move, and the buffer grows by doubling. The words after the list must be literals, reads of a scalar, or `lindex` and `llength` of such words, and with `K` they do not read `x`. The op evaluates them itself, after it reads `x` and, with `K`, empties it, so each error leaves `x` as Tcl leaves it. It checks at each run that `K` is a proc that gives its first argument. Each other case runs the general `set` command before any word.

`list_shimmer` runs before an inline `llength`, `lindex`, `dict get`, `dict exists`, or `dict size` reads a local variable (#284). When the cell holds text that is a list of two or more items, the cell gets the list, and the list keeps the text as its string form, as a Tcl object keeps both forms: `{a  b}` keeps its two spaces. The next read needs no parse. A list of one item or of none stays text, because such a list reads as the number of its item or as empty, and the text `{5}` is no number and `"   "` is not empty. As in Tcl, `eval` and `uplevel` run the items of a list as one command only for a pure list, with no string form; a list with a string runs its string as a script, so the text `puts a; puts b` stays two commands.

`store_elem` is `set name(index) value` for a literal plain name. It writes the element in the map of the array with no full name. A cell with a trace, a link to an element, or a scalar value goes to `setVar` with the full name.

`var_exists` is `info exists name` for a literal plain name in a proc. It tests the cell of the slot with `Var.exists`, the rule of the general command, and reads no trace. The cell keeps its ownership.

The ownership rule: a list that a cell owns is never in another place. So each value that a script can see stays the same. Two forms keep the ownership:

- `llength $v` and `lindex $v $i`, where the index is a literal or one plain variable, load `v` with the flag `x` 1. The load pushes the owned list and the cell keeps it. The `access` reads the list at once and replaces it on the stack with its result. Between the load and the access only loads of plain variables run, and the guard turns the inline forms off while a variable has a trace, so no script can see or change the list in that time.
- An `lset` or `lassign` that is the last command of an arm of `if` or `switch` drops its result when no code reads the result of the `if` or the `switch`. It then pushes an empty string for the arm.

Each other load of an owned cell ends the ownership first. A cell, a frame, and a compiled `Code` belong to one interpreter, and each thread has its own interpreter. A value goes to another thread only as a copy: `thread.share` copies it to the memory of the group, and `thread.unshare` makes a new value in the heap of the receiver. So an owned list never reaches another thread. The kept frames, the command sites, and the caches of TclOO belong to one interpreter too. `tests/jit/owned_lists.tcl` keeps copies of a list in other variables, `upvar`, `global`, an array, a dict, a list, a trace, a coroutine, and a return value.

The semantics of Tcl stay:

- A guard starts each inline form. It checks that each inlined name is the original core command and that the current namespace and its path have no command of that name. The check runs one time for each change of the command epoch. The command table counts its keys in a namespace with an inlined name. While that count is not zero, a change of the current namespace (`Interp.setNs`) also starts the check again, and the check looks up each inlined name in the current namespace and its path. The interpreter keeps the last two results of that part. A command such as `::foo::string` thus slows only the code that runs in `::foo`. The cost of the check does not grow with the count of commands.
- When the guard fails, it jumps to a cold block after the end of the code. The cold block runs the command on the general path, so `rename set foo` and a proc named `incr` work.
- `upvar`, `global`, `variable`, `uplevel`, and `info locals` use the same cells in `Frame.vars`. A slot can hold a link to a cell of another frame.
- A table of ranges maps an address to its commands and loops. An error adds each enclosing command to `errorInfo`. A `break` or a `continue` from a general command goes to the innermost loop.
- A cell can own a dict. `dict incr`, `dict set`, `dict lappend`, `dict append`, and `dict unset` with a dropped result then write to the buffer in place. `dict unset` moves the later pairs down by one pair and moves the positions of the hash table, so no key is hashed again. `dict update` and `dict with` write the values of their variables back in place after the script. The cell then owns the new dict of a general write too. Each general read of the cell ends the ownership first, so a copy of the value never changes.
- The guard, each loop pass, and each `invoke` use one step of the compute limit and check the memory limit.

## The evaluator

- The words of a command go on a stack of values, in chunks. A command returns its stack space when it ends. A loop with integer math allocates no memory.
- A proc call makes a frame. A frame is a small array of names and variable cells. Frames and cells go back to a free list when the call ends.
- A frame with 32 or more variables also has a hash index from a name to its first entry. A search of the frame adds the new entries to the index first. So a search of the global frame with many variables does not read each variable.
- A call with a compiled body, one word for each parameter, and no `args` goes through a fast path (`callProcFast`). A free frame keeps the entries and the cells of its last fast call, with the `Code` of that call. A new fast call of the same `Code` on that frame gives each cell its start value and writes no entry. The frame holds the `Code`, so its address cannot name another `Code`. Each other call, and each other use of the frame, gives the kept cells to the free list first. Each call drops the hash index of its frame, and the next search of a large frame makes it again.
- `vm.run` has a short entry for machine code that is ready, when the call does not come from the host. It has the checks of the full entry: the native stack, the nesting, and the value stack.
- `upvar` and `global` make a cell that links to another cell.
- The return codes are Zig errors: `TclError`, `TclReturn`, `TclBreak`, and `TclContinue`. The result of the interpreter holds the message or the value. `return -code` and `return -level` set the code and the level of a pending return.
- A return code above 4 (`return -code 5`) is the error `TclCustom`, with the number in `custom_code`.
- An error builds the trace in `errorInfo`, in the form of Tcl: the message, `while executing`, the command, the procedure and line, and `invoked from within`. The commands of the top level of a file (`source`, the program file) have the flag `Cmd.direct`: Tcl runs them with no bytecode, so an error in a literal body of `for`, `while`, or `if` there adds the context line of the body and the command to the trace.
- An error has a code (`errorCode`). `error msg info code`, `throw`, and `return -code error -errorcode` set it. Arithmetic errors, wrong argument counts, list syntax errors, and lookups have the codes of Tcl, such as `ARITH DIVZERO`. Other errors of core commands have the code `NONE`.
- `catch` and `try` use one function (`runCaught`). It gives the code, the result, and the options dict (`-code`, `-level`, `-errorcode`, `-errorinfo`, `-errorline`). `try` selects a handler (`on`, `trap`), runs `finally`, and gives the end of the script again when no handler matches.

## Namespaces

A namespace is a prefix of names (`ns.zig`).

- The command `a::b::f` has the key `a::b::f` in the one command table. The variable `a::b::x` is a global cell with the name `a::b::x`.
- The interpreter has a current namespace. A proc runs in the namespace of its name. A command name is looked up in the current namespace first, then in the global namespace.
- `namespace eval` runs a script in a frame of the namespace. A name that the frame does not have is the variable of the namespace, then the global variable, as in Tcl. A new name becomes a variable of the namespace.
- `uplevel` switches to the namespace of the frame that it goes to.
- A command site keeps the namespace of its lookup, so a script that runs in two namespaces looks its commands up again.
- `namespace import` copies the commands that the source namespace exports. `namespace ensemble create` makes a command that calls the exported commands, the `-subcommands`, or the `-map` words.
- `namespace path` adds namespaces to the command lookup. A name with no command goes to the `namespace unknown` handler, and then to `::unknown`.
- An import is a second key in the command table for one `Command`. The `name` field of the command gives its origin, so `namespace origin`, `rename`, and a delete follow the import.
- An ensemble has `-map`, `-subcommands`, `-parameters`, `-prefixes`, `-unknown`, and `configure`.
- `tcl::mathop` and `tcl::mathfunc` are namespaces of native commands. `expr` calls a function that a script defined in `tcl::mathfunc`. The parser selects the function when it compiles the expression, so a replacement after that compile has no effect on that expression.

## Regular expressions

`regex.zig` parses a pattern to a tree. It accepts the advanced, extended, basic, and literal syntaxes of `re_syntax.n`, with the embedded options, lookahead, and back references.

- A Thompson simulation finds the leftmost match and its longest end, or its shortest end when the first quantifier is non-greedy. Its time is the program size times the text length.
- A second pass splits the known span over the tree to find the capture groups. Each part of a concatenation takes the longest or shortest length that leaves a match for the rest. A table of failed spans keeps this pass polynomial. A group with a minimum count of 1 or more splits as the passes before the last one, and the last pass, which gives the text of the group.
- In the program, a back reference is a copy of its group with no assertion, so the program matches each text of the pattern, and more. The simulation gives each start and the ends to try, and the second pass checks each end. The compute limit bounds the search.
- Each 32 compute units of a matcher use one step of the compute limit. A repeat count is at most 255, and a program has at most 40 000 instructions.
- The compile of a pattern counts a step for each character of the pattern, each instruction, and each character that a range with `-nocase` reads. The first 1,024 steps are free. After them, 32 steps cost one compute unit, as in a search.
- Positions count characters. A cache with 64 places keeps the compiled patterns.

`regexp`, `regsub`, `switch -regexp` (with `-matchvar` and `-indexvar`), and `lsearch -regexp` use it.

## Strings

A string is UTF-8 bytes. The `string` subcommands and glob patterns work on characters. A string of ASCII uses the byte offsets directly. Other strings need a pass over the bytes for each call, so `string index` in a loop over a long string that is not ASCII is slow. `string map`, the regular expressions, and `format %c` still work on bytes. `ucd.zig` is a small model of Unicode classes and case maps. It covers ASCII, Latin, Greek, Cyrillic, the space characters, and the common punctuation blocks.

`binary format` and `binary scan` see a string as bytes: a character below 256 is one byte. A byte array has its bytes with no conversion.

## expr

`expr.zig` parses an expression into a tree and walks the tree. Two integers use a fast path with no string work. An integer that overflows 64 bits continues as a big integer, as in Tcl. A big integer has at most 2^20 bits. An operation on big integers uses compute units of the compute limit by the square of its size.

The functions are those of Tcl 8.6, and four additions for zslice: `clamp`, `lerp`, `noise2`, and `noise3`. `rand()` uses a fixed seed.

## Traces and element links

A variable with a trace has the cell form `.traced`, and `upvar a(i) x` makes the cell form `.elem`. The fast paths of the bytecode read only `.val`, so a read of these forms goes to the general path. A store checks the tag with one compare (`Var.plainStore`). While `var_traces` is above zero, the inline forms are off, and `foreach` stores through `setVar`. A command with an execution trace has a wrapper as its function, so a call of another command has no added cost. `tcl_precision` is a `.traced` cell that does not count in `var_traces`. Its write check sets the precision of the double output.

## Coroutines and tail calls

A coroutine has its own native stack, word stack, and frame chain. An exported assembly routine switches the stack on Linux and macOS (x86-64 and arm64) and on x86-64 Windows. The resumer swaps the fields of the interpreter around each switch. `max_native` is half of the stack of the coroutine. `compact` gives `InterpBusy` while a coroutine is suspended.

`tailcall` ends the proc with a private return code. The proc call then runs the command in a loop, so a chain of tail calls uses no native stack.

## Capabilities

`Interp.allow` turns on optional commands. The default interpreter has none. A build with modules has a small `package` command by default (`names`, `present`, `provide`, `require`, `vcompare`, `versions`, and `vsatisfies`). It loads a built-in module from memory and reads no file. A module that needs a capability gives an error without it, and a child interpreter installs each module itself. A child interpreter allocates through the counter of its parent, so the parent limit counts it. A call into a child passes the compute limit, the nesting counts, and the native stack base. A child that is deleted while it runs is freed when the last call leaves it. `compact` gives `InterpBusy` for an interpreter with capabilities.

### The event loop

One loop serves an interpreter and its children (`event.zig`). The state has the timers, the idle scripts, and the channels with a handler. One pass waits until a timer is due or a descriptor is ready, runs the handlers of the ready channels (of one channel, the handler that was added last is first), runs the due timers in the order of their times, and runs the idle scripts when no other script ran. A script of the pass cannot make the pass longer: a new timer or idle script runs in a later pass. Each script runs at the global level of its interpreter. An error goes to the handler of `interp bgerror` as an idle entry. `vwait` adds a trace to the variable that sets a flag and runs no script.

A channel that does not block keeps output that the peer has no room for. The loop writes the rest when the descriptor is ready. A close of such a channel keeps the descriptor under a hidden name until the output is gone.

### Sockets and processes

`sock.zig` has the network policy: `loopback`, a list of rules, or `any`. `sys.resolve` is the only name lookup. `sock.zig` checks each address against the policy before `sys.listenAt` or `sys.connectTo`, checks the peer address of a new connection again, and checks each peer that a server accepts. `proc.zig` resolves each program word to one full host path, checks the allowlist on that path, and runs only that path. It starts each pipeline as one process tree: a cgroup on Linux when the embedder can make one, and the process group with a scan of /proc when it cannot. It keeps each tree that can still have a process. The interpreter kills each tree when it ends, at the time limit of the embedder, and at a failed start. `exec` is not sandboxed.

### The platform interface

`sys.zig` has the host operations of channels, the event loop, and `socket`: read, write, close, seek, poll, the blocking mode, and the loopback socket calls. `fsroot.zig` has the root folder jail, and `proc.zig` has the process calls. These files have the Linux forms. A port to another system writes the same functions again.

## Safety and determinism

- In the default interpreter the commands `open`, `socket`, `exec`, `file`, `source`, `cd`, `glob`, `after`, `vwait`, and `update` do not exist. `clock`, `time`, and `timerate` exist: the capability `clock` is on by default, and `Interp.deny` turns it off (ztcl#2556). The library has no `exit` and no `load`. A test checks this.
- `puts` writes to a callback of the embedder.
- Compute limit: each command and each loop pass uses one compute unit. At zero, the script stops with an error. `catch` cannot catch this error.
- The nesting of scripts in scripts has a limit (2000 levels): `eval`, a loop body, a command substitution, `try`, `catch`. Before, `set s {eval $s}; eval $s` used up the native stack and crashed the process.
- `lsort` uses a merge sort with its buffer in the heap, so a compare command that sorts again uses little native stack.
- The nested scripts can use at most 5 MiB of native stack (`max_native`). A frame of the bytecode loop is large in a debug build, so the count of levels alone is not safe.
- A call of `subst`, an ensemble, or the unknown handler counts as one level of nesting.
- The nesting of calls has a limit (600 levels). The nesting of command substitutions and of an expression has a limit (200 levels), and an expression has at most 2000 nodes. A deep script gives an error and does not use up the native stack.
- A glob match goes back only to the last `*`. Its time is at most the pattern length times the string length. `string match`, `switch -glob`, `lsearch -glob`, and `dict filter` pay one compute unit for each 4,096 units of that product.
- A regular expression uses the compute limit (see above).
- A command whose work grows with a table, with a list, or with the size of its result uses the compute limit for that work. The rule and the commands are in [SECURITY.md](../../SECURITY.md#the-cpu-time-of-a-step).
- All memory comes from one heap (`src/heap.zig`) on the allocator that the embedder gives. The heap has pages of blocks in 32 size classes and large blocks for a request above 8 KiB. A heap below 2 MiB uses pages of 4 KiB, so a short script holds little memory. A child interpreter shares the heap of its parent.
- A collector frees the blocks that a script no longer reaches. It is a mark-and-sweep collector that does not move a block, and it finds pointers conservatively: each aligned word of a root or of a live block that has the address of a block (also an address inside the block) keeps the block. A number that looks like an address keeps a dead block. This costs memory and never safety.
- The roots on each target are the bytes of each `Interp` struct of the tree, the state of the point procs, each range from `addRoot`, each value from `hold`, and the pin list of a precise build. A native build also scans the native stack up to `native_base`, the callee-saved registers, the stack of the resumer of each running coroutine, and the stack block of each coroutine. A word on a native stack also keeps the block before it and the block after it, because an optimizing compiler can hold a pointer just outside a block. A block of a type with an alignment below the size of a pointer holds no pointer, and the mark does not read it.
- A collection starts at a safe point: the limit check between two commands or two bytecode instructions. An allocation does not start one, so a command that does not run a script never sees a collection. The check reads one field, `trip`. It holds the byte count, or the largest number when a collection is due. A collection is due at 4 MiB and at twice the live bytes, or at four times the live bytes after a collection that freed under half of the heap, or above `mem_limit`. The trigger reads byte counts and no clock. `--gc off` and `gc_on = false` turn the collector off. `--gc-stress N` starts a collection at each Nth safe point, and on a native target also at each Nth allocation. The gap grows by N for each 16 MiB of heap. The stress mode fills a freed block with the byte 0xDD in each build mode, so a missed root shows at once.
- A large heap marks on more than one thread. A pool of the process has up to 3 threads, one fewer than the processors and at most 7 with `mark_threads`. It starts after the first collection that keeps 16 MiB, and a mark then uses it when the last collection kept 16 MiB and the work list has a block of 256 KiB or 64 blocks. Each thread has its own work list and gives half of a long one to a shared queue, and a large block goes on the queue in pieces of 64 KiB. A mark bit goes in with an atomic OR after a plain read, so each block is scanned once, and the marked set is the set that the roots reach, in any order. The mark ends when each thread in it waits with an empty list and an empty queue. A worker that wakes later finds the end and stays out of it, so the pause does not wait for it. One heap at a time uses the pool, and a second one marks on its own thread. The stress mode sends each mark to the pool, so its tests cover this path.
- Only `eval`, `evalTop`, and `enterHost` make the native stack scannable. A host call of `evalCmd`, `call`, `callWords`, `evalScript`, or `vm.run` at nest 0 runs with no collection, also through a nested `eval`. So a missing `enterHost` costs memory and cannot free a live block. A stack range that is not valid stops the collection before the sweep.
- `script_cache` and `expr_cache` have tables outside the heap. An entry stays while the block of its text is live, and the mark then keeps its compiled form. So a collection does not change the count of compute units of a script.
- The text cache is a root, and its clock uses only the order of the calls. So a collection does not change which run of an event script or an `eval` text is its second run.
- A value from `eval` is valid until the next call into the interpreter. `hold` keeps it longer, and `release` ends that. A native command of the embedder keeps a value in a variable of the interpreter, or registers the memory that holds it with `addRoot`.
- WebAssembly uses the same heap in linear memory with precise roots. The WebAssembly GC proposal does not apply: Zig 0.16 has no `gc` target feature (`-mcpu=generic+gc` is an error) and emits linear-memory code, so a ztcl value cannot be a managed object. A module also cannot read its locals or its value stack, so a stack scan is not sound. The build collects only at a safe point of `vm.exec` when each native frame of the run is a clean frame: `evalTop`, `vm.run`, `vm.exec`, a proc call from bytecode, a direct call of `catch`, `try`, `eval`, `uplevel`, `apply`, `namespace eval`, `if`, `switch`, or a method, each body of a direct call of `for`, `while`, `foreach`, `lmap`, `lfilter`, `dict for`, `dict map`, or `dict filter script`, each compare command of a direct call of `lsort -command`, and a word that is one command substitution, such as `[lmap ...]`, in a command that the bytecode evaluates word by word (ztcl#1310). Each clean frame keeps its values on the word stack, in cells, or in the pin list. `vm.run` ends the chain unless its caller sets a token, so a new native command is safe with no change. While another native command runs, for example `dict update`, the collection waits for the next clean safe point, and the memory limit still applies. `-Dgc-precise=true` builds these rules on a native target, so the stress tests run them with safety checks.
- A memory limit (`mem_limit`). A counter between the heap and the allocator of the embedder counts the bytes. When the count is above the limit, the next command or loop pass stops the script with the error `the script used too much memory`. `catch` and `try` cannot catch it. The counter also has a hard cap: twice the `mem_limit` of the root interpreter. It refuses each request above the cap, and the script then stops with the same error. Each growth step of a builder, such as the string form of a list or `string repeat`, gets its memory through the counter, so the cap holds inside one command. One command can go above the limit by at most the limit. The cap allows twice the limit because a command makes garbage that only the next safe point can collect. A memory error can leave live data above the limit. A top-level `evalTop` that starts above the limit runs a collection first. If the live data stays above the limit, the flag `over_start` of the counter makes only the hard cap apply, so the script can free the data. A collection that brings the count below the limit clears the flag.
- `reset` makes the interpreter new and frees the heap. The limits, the output, the seed, the root folder, and the data of the embedder stay. The current folder goes back to the folder before the first `cd`. The embedder loads its scripts again after a reset.
- `src/edge/handler.zig` runs each request of a server on one interpreter with a `reset` before it. `reset` also puts back the start value of `rand()`, which is entropy of the host, and Tcl 8.6, so the worker sets the seed and Tcl 9.1 again.
- `compact` frees the memory of past evaluations and keeps the commands, procs, namespaces, point programs, and variables. It copies them to a new heap and frees the old heap. The embedder lists each value that must stay valid in `roots`, and each root gets its new address. All other values from before the call are invalid. The compiled forms stay behind, so a proc compiles again at its next call. A shared list stays shared, and overlapping strings copy once. After an allocation error the interpreter stays as it was. A call inside a running script returns `error.InterpBusy`. During the call, the old and the new heap both exist.
- Not bounded yet: the time of `lsort`.
- `tcl_platform` has the same fixed values on all platforms.
- `info commands` and `array names` have a fixed order.

## The JIT compiler

The JIT is off by default. On x86-64 Linux, `-Djit` builds it, and an embedder turns it on with `Interp.enableJit`. [The JIT plan](jit.md) has the reasons and the later tiers. Milestone 1 is tier 1:

- `vm.run` calls `jit.prepare` one time for each call of a `Code`. A proc body compiles at its second call, and a body with a loop at its first call. `--jit-threshold N` sets the count. A `Code` that fails to compile, and each script outside a proc, stays in the interpreter.
- Before a compile, the verifier checks each instruction and gives the static stack depth of each address. The machine code has no stack pointer: a stack value has a fixed offset.
- Each instruction becomes one template. The state at each instruction boundary equals the state of the interpreter: the values are on the value stack and in the cells. The fast paths of `step`, `guard`, `push`, `load`, `store`, the jumps, `+`, `-`, `*`, the compares, and `incr` check each tag and run with no call. Each other case calls the helper of the instruction. The helper runs the function of `vm.exec` for that instruction. So each slow path has one implementation.
- An error stub writes the address and the depth of its instruction, and `run` handles the error as for `exec`: the error trace, `break`, `continue`, and the return codes.
- The compute limit and the memory check run at the same instructions as in the interpreter. A test compares the compute units of each script in both modes, and a sweep compares the stop at each compute limit.
- No value is in a register across a helper call, so the collector finds each value in the value stack and the cells. The memory of the JIT comes from the allocator of the embedder and is outside `mem_limit`. `Options.mem_limit` (16 MiB) bounds the region and the records of an interpreter and its children.
- No value of a script is an immediate operand, and the code has no absolute address. A page is writable or executable, never both, and an executable page never becomes writable again.
- `reset`, `compact`, and `deinit` free the machine code. A flush gets a new generation number, and a `Code` runs its function only when its number equals the number of the state.

## Point procs: the fast path

`point proc name {fields} {body}` makes two things from one body.

1. A normal proc. `point.runSlow` calls it once for each point. This is the slow path, for tests of one point.
2. A vector program. `Program.run` runs it over points in a struct of arrays (`x[]`, `y[]`, `z[]`, the feature numbers, and the output arrays).

The check accepts only numbers, local `set`, `if` / `elseif` / `else`, `return` with no value, `expr` with the math functions, `noise3` and `noise2`, a compare of the feature with a name, and the output commands (`offset`, `move`, `width`, `flow`, `speed`, `skip`). For all other code, it gives an error with the line and the reason when the script loads.

The vector program:

- Each value is a register: one f64 for each point of a block of 1024 points.
- Each operation runs over the whole block, so the cost of the interpreter is paid once for each block. The compiler of Zig turns the simple loops into SIMD code.
- A register of an input field points into the input column, so the field has no copy. When an output column overlaps an input column, the field is copied to its register.
- An `if` makes a mask register. A `set` or an output in a branch is a select between the new value and the old value. A `return` adds the mask of its branch to the mask of the points that returned.
- `noise3` skips the points outside the mask.
- The check tracks if a value is an integer or a double in the normal interpreter. Two integers divide as integers on both paths. The check refuses a division where the kind differs between points.
- A program is read-only when it runs. Two threads can run one program, each with its own scratch memory.

A test runs the fuzzy skin proc, and a second proc with branches, on both paths and compares all outputs bit for bit.

Both paths apply the same limits to the outputs at the end (`point.bound`), so the bits stay equal. The unit is the line width of the point (the `width` input, or 0.4 when the points have no width). The rule, for each point:

- An output that is not finite becomes its start value: 0, or the width input for `width`.
- `offset` stays in -1 to 1 line widths.
- The vector of `move` keeps its direction, and its length is at most one line width.
- `width` stays between 0.25 and 2 times the width input.
- `flow` and `speed` have no limit yet.

The embedder changes the numbers in `Points.limits`. The seed of `noise2` and `noise3` is `Points.seed` on both paths, and `Interp.noise_seed` for a normal script. The noise code has 8 lanes in two AVX2 registers, with each hash in a 64-bit lane. It keeps the 8 corner hashes of the last group of points and uses them again when the next group is in the same cells.

Known differences of the two paths: an integer division by zero is an error on the slow path and gives Inf or NaN on the fast path, and integers above 2^53 lose bits on the fast path.
