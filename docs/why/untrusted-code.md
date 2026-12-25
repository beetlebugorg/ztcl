# Why ztcl: run code that you do not trust

A script in ztcl reaches no file, network, or program until the host turns it on, and the script stops at the limits that the host sets.

## Who has this problem

Your program runs plugins, rules, or scripts that its users wrote. Or it runs code that a model wrote. You did not read this code, and it can have a bug or a bad intent. It must do its work, and it must not read your files or use all of your CPU.

## What people use today

- A Lua state with a reduced table of globals.
- An isolate of a JavaScript engine, such as the V8 isolates.
- A WebAssembly runtime with a limit on the work of a module.
- A container or a virtual machine for each run.
- The safe interpreters of Tcl, `interp create -safe`.

## What ztcl gives

| Claim | Proof |
|---|---|
| A new interpreter has no command for files, sockets, or processes. Each one is a capability that the host turns on by name. | [`src/interp_tests.zig`](../../src/interp_tests.zig): `the optional commands are absent by default` |
| A child interpreter never has more capabilities than its parent. | [`src/interp_tests.zig`](../../src/interp_tests.zig): `a child has no more capabilities than its parent` |
| With the capability `socket` on, a script reaches only the loopback addresses until the host sets another network policy. | [`src/sockets_tests.zig`](../../src/sockets_tests.zig): `socket accepts only loopback addresses by default` |
| A script stops at its compute limit, and `catch` cannot catch that error. | The example below, and [`tests/usecases.tcl`](../../tests/usecases.tcl): `spin stops at the compute limit` |
| A script stops at its memory limit, and `catch` cannot catch that error. | [`src/limits_tests.zig`](../../src/limits_tests.zig): `a request above twice the memory limit stops the script, and catch cannot catch it` |
| The same script uses the same count of compute units on each run, with the JIT on and off. | [`src/meter_tests.zig`](../../src/meter_tests.zig): `ztcl::meter run counts the same units on each run` and `a thread counts the same units with the JIT on and off` |
| A plugin can run in its own thread, in a child process with the sandbox of the system, or in a Linux guest. | [`tests/usecases.tcl`](../../tests/usecases.tcl): `foreach lv $levels` runs the levels `interp` and `process`. [Isolated threads](../isolation.md#the-levels) has the level `vm`. |

## Example

The host runs each script in a thread with no capability and a limit of 100,000 compute units. The second script has a loop with no end inside a `catch`:

<!-- run: --allow thread -->
```tcl
proc try_script {name script} {
    set t [thread::create -joinable -caps {} -compute 100000]
    set failed [catch {thread::send $t $script} result]
    puts "$name: [expr {$failed ? "stopped" : "ok"}]: $result"
    catch {thread::release $t}
    catch {thread::join $t}
}

try_script sum {expr {19 + 23}}
try_script loop {catch {while 1 {}}; set done yes}
try_script reader {open /etc/passwd}
try_script caller {socket example.com 80}
try_script starter {exec sh -c id}
```

```text
sum: ok: 42
loop: stopped: compute limit reached
reader: stopped: invalid command name "open"
caller: stopped: invalid command name "socket"
starter: stopped: invalid command name "exec"
```

## The limits of this claim

- ztcl is experimental, and this version is a beta. Do not use it as the only barrier around hostile scripts.
- A new interpreter of the library has no compute limit and no memory limit. The host must set them.
- `exec` is not sandboxed. Never give it to code that you do not trust.
- `load` of C packages, in a build with `-Dcext`, is not sandboxed.
- The capability `clock` is on in a new interpreter, so a script can read the time. `--deny clock` or `Interp.deny` turns it off.
- A wait uses no compute units, so the compute limit does not end it.
- The levels `process` and `vm` need features of the system ([Isolated threads](../isolation.md#the-sandbox-of-each-system)).

## Next

- [Run untrusted code](../usecases/untrusted-code.md): a program that runs six plugins, four of them bad.
- [Meter and bill scripts](../usecases/metering.md)
- [Limits and capabilities](../limits.md)
- [Security model](../../SECURITY.md): the trust boundary and the known limits.
- [Isolated threads](../isolation.md)
