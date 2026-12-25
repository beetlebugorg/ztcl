# Why ztcl: run code that you do not trust

A script starts with no access to the host, and it stops at the limits that you set.

## Who has this problem

You have a program that runs code of other people: plugins, rules, scripts of your users, or code that an agent wrote. A script can loop with no end, fill the memory, or read your files. You want to run it in your program, and you want to give it only what it needs.

## What people use today

- A Lua state with a reduced global table.
- A JavaScript isolate, such as the isolates of V8.
- A WebAssembly runtime that counts fuel.
- A container or a virtual machine for each run.
- The safe interpreters of Tcl (`interp create -safe`).

## What ztcl gives

| Claim | Proof |
|---|---|
| A script has no files, network, processes, or environment until the host turns them on. | The test "the optional commands are absent by default" in [`interp_tests.zig`](../../src/interp_tests.zig) |
| A child interpreter never has more capabilities than its parent. | The test "a child has no more capabilities than its parent" in [`interp_tests.zig`](../../src/interp_tests.zig) |
| With `socket` on, a script reaches only loopback addresses by default. | The test "socket accepts only loopback addresses by default" in [`sockets_tests.zig`](../../src/sockets_tests.zig) |
| A script stops at its compute limit and at its memory limit, and `catch` cannot catch these errors. | The plugins `spin` and `hog` in [`usecases.tcl`](../../tests/usecases.tcl), and the example below |
| A script with no capability uses the same compute units on each run, with the JIT on and off. | The tests "`ztcl::meter run` counts the same units on each run" and "a thread counts the same units with the JIT on and off" in [`meter_tests.zig`](../../src/meter_tests.zig) |
| A plugin can run in a thread of its own, in a process with the sandbox of the system, or in a Linux guest. | The levels `interp` and `process` in [`usecases.tcl`](../../tests/usecases.tcl), and [Isolated threads](../isolation.md) for `vm` |

## Example

The script asks what it can reach. No command opens a file or a socket, or starts a program:

<!-- run -->
```tcl
foreach command {open socket exec glob} {
    puts "$command: [llength [info commands $command]]"
}
puts [catch {open /etc/passwd} message]
puts $message
```

```text
open: 0
socket: 0
exec: 0
glob: 0
1
invalid command name "open"
```

This script loops with no end, and `catch` does not stop the limit:

```tcl
puts "start"
catch {while 1 {}} message
puts "never here"
```

`ztcl --compute 100000 loop.tcl` prints `start`, and then the error:

```text
loop.tcl:2: compute limit reached
```

## The limits of this claim

- ztcl is a beta. [Security](../../SECURITY.md) has the threat model, and it says that ztcl must not be the only barrier around hostile scripts.
- `exec` has no sandbox. Never turn it on for a script that you do not trust.
- A C package that `load` brings in runs with no limit.
- The levels `process` and `vm` need features of the system. [Isolated threads](../isolation.md) lists them for each system.

## Next

- [Use case: run untrusted code](../usecases/untrusted-code.md)
- [Use case: meter and bill scripts](../usecases/metering.md)
- [Limits and capabilities](../limits.md)
- [Security](../../SECURITY.md)
- [Isolated threads](../isolation.md)
