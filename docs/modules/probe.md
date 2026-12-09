# Module `ztcl::probe`

`ztcl::probe` records the state of a running script at the places that you choose, with no change to the code of the script. A probe has a target: a proc, a line of a proc body, a command, a variable, or each error. Each time the target runs, the probe can test a condition and capture values. The records go in a ring buffer, and a query gives them back as Tcl dicts or as lines of JSON.

The module needs no capability. It reads no file and gives a script no access to the host. It is in each native build and in the WebAssembly shell of the site (`ztcl-shell.wasm`). The WebAssembly library `ztcl.wasm` leaves it out, because that file has a size limit.

[Debugging](../debugging.md) has `ztcl debug`, which runs a script with probes and writes a report, and its tools for agents.

<!-- run -->
```tcl
package require ztcl::probe
proc parse {n} {
    set toks {}
    for {set i 0} {$i < $n} {incr i} {
        lappend toks t$i
    }
    return [llength $toks]
}
ztcl::probe add -proc parse -line 4 -if {$i % 2 == 0} -capture {i [llength $toks]}
parse 5
foreach r [ztcl::probe records -where {i > 1}] {
    puts [dict get $r values]
}
```

```text
i 2 {[llength $toks]} 2
i 4 {[llength $toks]} 4
```

## Try it

The shell below has the module and the proc `parse` of the example. Type `ztcl::probe add -proc parse -capture n`, then `parse 3`, and then `ztcl::probe records -json`.

<!-- shell -->
```tcl
package require ztcl::probe
proc parse {n} {
    set toks {}
    for {set i 0} {$i < $n} {incr i} {
        lappend toks t$i
    }
    return [llength $toks]
}
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::probe)

| Command | Description |
|---|---|
| [`ztcl::probe add -proc NAME ?-line N? ?OPTION VALUE ...?` or `ztcl::probe add -command NAME ?-leave? ?OPTION VALUE ...?` or `ztcl::probe add -var NAME ?-ops LIST? ?OPTION VALUE ...?` or `ztcl::probe add -error ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-probe/add/) | Adds a probe and gives its id. |
| [`ztcl::probe records ?-probe ID? ?-since SEQ? ?-where EXPR? ?-first N? ?-last N? ?-json?`](https://beetlebug.org/ztcl/reference/ztcl-probe/records/) | Gives the records that match, the oldest first. |
| [`ztcl::probe list`](https://beetlebug.org/ztcl/reference/ztcl-probe/list/) | Gives a dict for each probe. |
| [`ztcl::probe remove ID\|all`](https://beetlebug.org/ztcl/reference/ztcl-probe/remove/) | Removes a probe, or each probe. |
| [`ztcl::probe clear`](https://beetlebug.org/ztcl/reference/ztcl-probe/clear/) | Removes each record. |
| [`ztcl::probe configure ?-size N? ?-budget N? ?-maxlen N?`](https://beetlebug.org/ztcl/reference/ztcl-probe/configure/) | Gives or sets the size of the ring, the budget of a hit, and the length of a value. |

[//]: # (end commands)

## Costs and limits

- With no probe, no code of the module runs. The compiled code of the procs has no probe instruction, and no variable or command has a probe entry.
- A probe uses no compute units of the script. The condition and the captures run with their own budget, and the interpreter gets its count back after them. An error of a condition or a capture goes in the record or in the error count, and the script does not see it. The result, the error state, and `errorInfo` of the script stay the same.
- A probe on a proc or a line compiles the body of that proc again with probe instructions, at its next call. Such a body runs in the bytecode interpreter: the JIT does not compile it. Each other proc keeps its machine code. When the last probe of the proc goes, the body compiles again with no probe.
- A probe on a variable uses the general path for the operations on that variable only. Other code keeps its inline forms, because a probe entry is not a trace of `trace add variable`.
- A probe on a command that is not a proc uses the wrapper of the execution traces. A probe on an inlined core command, such as `set` or `string`, turns the inline forms off while it exists.
- The records are in the memory of the embedder, outside the memory limit of the script. The probes themselves are small, and they are in the heap of the script. A capture runs in the heap of the script, so the memory count of the script can go up by the size of the captured values until the next collection.
- A probe does not run inside another probe.
- A line probe finds the commands of the body, of the bodies of `if`, `while`, `for`, `foreach`, and `switch`, and of each braced word with a space or a newline, such as the body of `catch`. A script that the body makes at run time, such as the text of `eval $cmd`, gets no line probe.
- `reset` and `compact` remove each probe and each record. `compact` inside a running script keeps them.

## The embedder API

ztk and other embedders use the engine from Zig, in `src/probe.zig`:

| Function | What it does |
|---|---|
| `probe.add(it, spec) !u32` | Adds a probe. `Spec` has the fields of the options above. |
| `probe.remove(it, id) bool` | Removes a probe. |
| `probe.select(it, query) ![]const *const Record` | The records that match a `Query`: `probe`, `since`, `where`, `first`, `last`. |
| `probe.writeJson(a, out, record)` | Writes one record as one line of JSON. |
| `probe.toDict(it, record) !Value` | A record as a Tcl dict. |
| `probe.state(it) !*State` | The state. Set `sink` to get each new record at once, for a live view. |
| `probe.clear(state)`, `probe.setSize(state, n)` | Remove the records, or change the size of the ring. |

A `Record` has `seq`, `units`, `thread`, `probe`, `kind`, `fields` (key and value pairs), and `values` (the captured values). Its strings belong to the state. A record in the ring stays valid until the ring drops it, or until `clear`, `setSize`, `reset`, `compact`, or `deinit`. A sink gets a record that is valid only during the call.
