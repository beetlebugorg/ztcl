# Embedding in Zig

## Add the package

```sh
zig fetch --save git+https://github.com/beetlebugorg/ztcl
```

```zig
// build.zig
const dep = b.dependency("ztcl", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("ztcl", dep.module("ztcl"));
```

## Run a script

An `Interp` must not move after `init`. Set the limits before you run a script from an untrusted source.

```zig
var it: ztcl.Interp = undefined;
try it.init(gpa);
defer it.deinit();
it.compute_limit = 1_000_000;
it.mem_limit = 64 << 20;
const v = try it.eval("expr {6 * 7}");
const text = try it.str(v);
```

On `error.TclError`, `it.result` holds the message and `it.err.line` holds the line.

| Field or function | Use |
|---|---|
| `compute_limit` | The compute units left. The default has no limit. |
| `mem_limit` | The memory limit in bytes. A request fails when the heap then holds more than twice this count. A memory error can leave live data above the limit. A top-level `eval` that starts above the limit runs a collection first. While the live data stays above the limit, only the hard cap applies to that `eval`. |
| `output` | The callback of `puts`. With no callback, the output is dropped. |
| `noise_seed` | The seed of `noise2` and `noise3`. |
| `user` | A pointer for the embedder. |
| `register(name, fn)` | Adds a native command. |
| `reset()` | Frees the heap and makes the interpreter new. The limits, output, seed, and `user` stay. |
| `hold(v)`, `release(v)` | `hold` keeps a value and each block that it reaches until `release`. A value from `eval` is valid until the next call into the interpreter. An allocation with `it.alloc()` is such a call: `hold` the value first, or copy it with an allocator of your own. `release` it when you do not need it. `compact` ends each hold. |
| `addRoot(bytes)`, `removeRoot(bytes)` | Registers a range of memory of the embedder that holds values. The collector reads each aligned word of the range as a possible pointer. |
| `collect()` | Runs a collection now. Between evaluations, only the roots keep a value. |
| `enterHost()`, `leaveHost()` | Let the collector run during host calls of `evalCmd`, `call`, or `callWords`, and scan the frame of the calling function. With no `enterHost`, these calls run with no collection, and the memory limit stops a long script. `eval` needs neither call. |
| `gc_on` | False turns the collector off. The memory limit is then exact. |
| `counter.spare.max` | The most bytes of free heap pages that the interpreter keeps for its next pages (default 16 MiB). The memory count does not include them. `deinit`, `reset`, and `compact` give them back. 0 gives each free page back at once. |
| `compact(roots, opts)` | Frees the memory of past evaluations and keeps the commands, procs, namespaces, and point programs. `.vars = .clear` also drops the variables. Each value in `roots` gets a new address. All other values from before the call are invalid. Call it between evaluations. It returns `error.InterpBusy` for an interpreter with a capability, a child, a coroutine, or a TclOO object. |

## The JIT

On x86-64 Linux, arm64 Linux, and arm64 macOS, the default build has a compiler from bytecode to machine code. `Interp.init` turns it on with the default options. `enableJit` sets other options, and `disableJit` turns it off:

```zig
try it.init(gpa);
_ = it.enableJit(.{ .threshold = 0 }); // false: no JIT in the build or the system
it.disableJit();                       // the interpreter only
```

| Option | Description |
|---|---|
| `tier2` | Tier 2 for hot loops (default true). |
| `threshold` | The calls of a proc before it compiles (default 2). 0 compiles before the first run. A body with a loop compiles at its first call. |
| `mem_limit` | The most bytes of executable memory and JIT data of the interpreter and its children (default 16 MiB). It is outside the `mem_limit` of the interpreter. |

- A script cannot turn the JIT on or off, or see it. With the JIT on, a script gives the same output, the same compute units, and the same memory count.
- `jitState` gives `on`, `not_built`, `refused`, or `off`. `enableJit` returns false, and `jitState` gives `refused` or `not_built`, when the build has `-Djit=false`, the target has no backend, the layout probe fails, or the system refuses executable memory (for example SELinux `execmem` rules, a seccomp filter, or `PR_SET_MDWE`). A build with `-Dgc-precise=true` has no JIT.
- A child interpreter and a thread get the JIT only when the parent has it, with the options of the parent. Call `disableJit` before a script makes a child or a thread.
- On arm64 macOS, an app with the hardened runtime needs the entitlement `com.apple.security.cs.allow-jit`. Without it, the JIT is off and the interpreter runs each script. ztcl never needs `com.apple.security.cs.allow-unsigned-executable-memory` or `com.apple.security.cs.disable-executable-page-protection`. Do not add them for ztcl. The JIT compiles on the thread of the interpreter.
- `reset`, `compact`, and `deinit` free the machine code.
- The JIT is not a capability, so `compact` accepts an interpreter with the JIT on.

## Point procs

`point.install` adds the `point` command. This complete program runs a point proc over two points:

```zig
const std = @import("std");
const ztcl = @import("ztcl");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var state: ztcl.point.State = .{};
    var it: ztcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    it.mem_limit = 64 << 20;
    try ztcl.point.install(&it, &state);

    _ = try it.eval(
        \\point proc fuzzy {x y z feature} {
        \\    if {$feature ne "outer_wall"} { return }
        \\    set n [noise3 $x $y [expr {$z * 4}]]
        \\    offset [expr {$n * 0.3}]
        \\}
    );
    const program = state.program("fuzzy").?;

    const x = [_]f64{ 1.5, 2.5 };
    const y = [_]f64{ 0.5, 0.25 };
    const z = [_]f64{ 0.2, 0.2 };
    const feature = [_]u8{ 0, 1 }; // outer_wall, inner_wall
    var offset = [_]f64{ 0, 0 };

    var points: ztcl.point.Points = .{ .len = 2, .feature = &feature };
    points.in[@intFromEnum(ztcl.point.Field.x)] = &x;
    points.in[@intFromEnum(ztcl.point.Field.y)] = &y;
    points.in[@intFromEnum(ztcl.point.Field.z)] = &z;
    points.out[@intFromEnum(ztcl.point.Out.offset)] = &offset;

    const scratch = try gpa.alloc(f64, program.scratchLen());
    defer gpa.free(scratch);
    program.run(&points, scratch);
    std.debug.print("{d} {d}\n", .{ offset[0], offset[1] });
}
```

A program is read-only when it runs. Two threads can run one program if each thread has its own scratch memory.

## Capabilities

The default interpreter has no host access. `Interp.allow` turns on optional commands, and each one needs data from the embedder:

```zig
const cap = ztcl.interp.Capability;
try it.allow(@intFromEnum(cap.channels) | @intFromEnum(cap.event) | @intFromEnum(cap.socket));
it.hosts.event = .{ .now = myTicks, .sleep = mySleep }; // the clock of the event loop
it.hosts.net = (try ztcl.sock.parsePolicy(gpa, "allow=10.0.0.0/8:443,build.example:8080")).?;
ztcl.sys.ignorePipeSignal(); // a write to a closed peer is an error, with no signal
```

| Capability | Data of the embedder |
|---|---|
| `clock` | `Interp.hosts.clock`: the time, the zone data of a name, and the zone of the system (`local`). With no `local`, the local zone is UTC. `clock` is on in a new interpreter. When the embedder sets no host, it has the clock and the zoneinfo of the system, with UTC as the local zone. `Host.precision` rounds the times down, such as 1000 for multiples of 1 ms (`ztcl_set_clock_precision` in C). `it.deny(@backingInt(ztcl.interp.Capability.clock))` turns it off. |
| `channels`, `file` | `ztcl.fsroot.setRoot`: the one root folder. On Windows its paths follow the rules of Windows, as in tclsh: the root is the drive of the real root folder (`C:/`), and another drive, a share, or a device path is outside it. `ztcl.fsroot.setWindowsPaths(it, false)` after `setRoot` gives it the paths of POSIX. Or `ztcl.fsroot.setHost`: the real paths of the host, as in tclsh. Or `ztcl.fsroot.setReadOnly`: a list of host folders for reading only, and `ztcl.fsroot.setFolders`: that list and a list of host folders for reading and writing ([Limits](limits.md#read-only-folders)). Or `ztcl.memfs.mount`: a root folder in memory ([A root folder in memory](#a-root-folder-in-memory)). |
| `event` | `Interp.hosts.event`: a clock that does not go back, and a sleep. |
| `socket` | `Interp.hosts.net`: the network policy. The default is `loopback`. A rule is an address, a range, a host, or `*.SUFFIX` for each host below SUFFIX, each with an optional port. `Interp.hosts.net_ask`, with `net_ask_ctx`, is called when the policy refuses a connection of the root interpreter, or its DNS lookup, with the host and the port: an app can ask its user. When it returns true it has changed `Interp.hosts.net`, and the check runs once again. |
| `exec` | `Interp.hosts.exec`: the program list, the list of files below the root, the time limit, and the environment. |
| `launch` | `Interp.hosts.launch`: an opener for `ztcl::open` in place of the system. It gets the URL or the full host path of the file. |
| `registry` | `Interp.hosts.registry_allow`: the registry keys that a script reaches, with the keys below them. |
| `credential` | `Interp.hosts.credential_allow`: the services of the credentials that a script reaches. |
| `keychain` | `Interp.hosts.keychain_allow`: the keychain services that `ztcl::mac::keychain` reaches. |
| `defaults` | `Interp.hosts.defaults_allow`: the defaults domains that `ztcl::mac::defaults` reaches. |
| `notify` | `Interp.hosts.notify`: a notifier for `ztcl::notify` in place of the system. It gets the title, the subtitle, and the body. An app in a macOS bundle can show them with `UNUserNotificationCenter`. |
| `service` | `Interp.hosts.env`: `ztcl::service` reads `NOTIFY_SOCKET`, `WATCHDOG_USEC`, and `WATCHDOG_PID` there. An embedder with no environment gives a script no service manager. |
| `device` | `Interp.hosts.device`: the services of `ztcl::device`, a table of `battery`, `network`, `vibrate`, `haptic`, `watch`, and `stop`, each one optional. `watch` gets a `Sink`, and the host calls `Sink.post` with each reading, from any thread. |
| `location` | `Interp.hosts.device`: `location_status` and `locate` for `ztcl::location`, with `stop`. `locate` gets a `Sink`, and the host posts a position, a permission, or a failure. |
| `sensors` | `Interp.hosts.device`: `motion_has` and `motion` for `ztcl::motion`, with `stop`. `motion` gets a `Sink`, and the host posts each reading in the units of `docs/modules/motion.md`. |
| `audio` | `Interp.hosts.device`: `session`, `play`, and `volume` for `ztcl::audio`, with `stop`. `play` gets the bytes of a sound and a `Sink`, and the host posts the end of the sound as a `sound` reading, from any thread. |
| `vm` | `Interp.hosts.vm`: the most CPUs and memory of one guest, and the most guests at once. The program needs the entitlement `com.apple.security.virtualization` on macOS. |

`exec` is not sandboxed. A process that a script starts has the full power of the user. Give a program list and a time limit, and turn `exec` on only for scripts that you trust. An entry of `allow` is a bare name or a full host path. The `PATH` of `env` must have only full paths. A file below the root folder runs only when `allow_root` lists it. See [the rules of `exec`](../SECURITY.md#the-rules-of-exec).

### File watchers

With `file`, a script also has `ztcl::watch`. It reports the changes below a folder of the root folder. `changes` does not block, so an embedder with its own event loop calls it from a timer.

```tcl
set w [ztcl::watch add -recursive /src]
ztcl::watch changes $w   ;# {created /src/a.tcl} {modified /src/b.tcl}
ztcl::watch remove $w
```

The kinds are `created`, `modified`, `deleted`, `moved`, and `overflow` (more than 4,096 changes: read the folder again). `ztcl::watch fd $w` gives the descriptor, for a loop that waits on descriptors. Linux (inotify), macOS (FSEvents), and Windows (`ReadDirectoryChangesW`) have the watcher.

### Programs on a pseudo-terminal

With `exec`, a script also has `ztcl::pty`. It starts a program on a pseudo-terminal (PTY) and gives the other side as a binary channel. The program list, the environment, and the time limit of `hosts.exec` apply. `TERM=xterm-256color` is added when `env` has no `TERM`. The reads and writes need the `channels` capability, and `fileevent` needs the event loop.

```tcl
set t [ztcl::pty spawn -size {80 24} /bin/sh]
fconfigure $t -blocking 0
fileevent $t readable [list apply {{t} {puts -nonewline [read $t]}} $t]
puts $t "echo hello"
ztcl::pty resize $t 100 30
ztcl::pty status $t   ;# running, {exit code}, or {signal NAME}
close $t              ;# SIGHUP, then SIGKILL after 500 ms
```

`-cwd dir` names a folder below the root folder, and it needs `file`. `ztcl::pty kill $t ?signal?` sends a signal to the process group of the program. Linux, macOS, and Windows have the PTY. On Windows it is a pseudo console (ConPTY): the program gets the escape sequences of a VT terminal, `kill` with `INT` sends Ctrl-C, and each other signal ends the program and each process that it started. The plan is in `docs/dev/pty.md`.

### Threads

The capability `thread` adds `thread::*`, `tsv::*`, `tpool::*`, and the mutexes and conditions. Set `Interp.thread_limits` before the call of `allow`:

```zig
it.thread_limits = .{ .max_threads = 4, .compute_limit = 10_000_000, .mem_limit = 64 << 20, .total_mem = 256 << 20 };
try it.allow(@intFromEnum(cap.thread) | @intFromEnum(cap.event));
```

| Field of `thread.Limits` | Default | What it limits |
|---|---|---|
| `max_threads` | 256 | The threads at the level `interp` that run at one time, the workers of the pools included. |
| `max_process` | 32 | The threads at the level `process` that run at one time. |
| `max_vm` | 4 | The threads at the level `vm` that run at one time. |
| `compute_limit` | the compute limit of the host | The compute units of one thread. |
| `mem_limit` | 256 MiB | The heap of one thread. |
| `total_compute` | no limit | The compute units of all threads together. |
| `total_mem` | 1 GiB | The memory of all threads together, with the shared variables and the queues. |
| `max_queue` | 10,000 | The messages that wait in the queue of one thread. |

- The allocator that you give to `Interp.init` must be safe for threads. Each thread allocates its heap and the memory of the group from it.
- The output callback runs under a lock of the group, so it needs no lock of its own.
- `deinit` and `reset` of the host stop each thread, wake each wait, and join each thread before they return.
- A thread that passes a limit stops alone, and the host keeps running.

[Threads](threads.md) has the model and the differences from the Thread package.

### Threads on the web

[WebAssembly](webassembly.md#threads) has the two modes of the capability `thread` in a browser. The `shared` mode needs a cross-origin isolated page. The server of the page must send these headers with the page and with each worker script:

```text
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

GitHub Pages cannot set headers. A service worker can add them, because the browser gives each response of the site to the service worker first:

1. Put a service worker script next to the page. Its `fetch` handler calls `fetch(event.request)` and returns a new `Response` with the same body and status, and with the two headers added.
2. The page registers the script. A service worker controls only the pages that load after its registration, so the page loads one more time after the first registration.
3. After the second load, `crossOriginIsolated` is true, and `ThreadInterp` picks the `shared` mode.

`docs/site/playground/coi.js` is such a service worker. It has limits:

- The first visit loads the page two times.
- A browser with no service worker, or with service workers off (for example some private windows), gets no isolation. `ThreadInterp` then uses the `async` mode.
- With `require-corp`, the page can load a resource of another origin only when that origin sends `Cross-Origin-Resource-Policy` or CORS headers.

## A root folder in memory

A program with no file system of its own, such as a build for a web page (wasm32-freestanding), gives the interpreter a root folder in memory. The file commands and the file channels work in it as in a root folder of the host: a script sees `/`, and a `..` above the root is an error. `channels` gives `open`, and `file` gives `file`, `glob`, and `cd`. With no capability the interpreter has none of them. On wasm32-freestanding, build ztcl with `-Dmemfs=true` (`b.dependency("ztcl", .{ .memfs = true })`): without it that target has no file and channel commands, and its wasm files stay small.

```zig
const fs = try ztcl.memfs.mount(&it, .{ .ctx = store, .now = storeNow, .changed = storeChanged });
try ztcl.memfs.load(fs, "store/collection.json", saved_bytes, saved_mtime);
try it.allow(@intFromEnum(cap.channels) | @intFromEnum(cap.file));
```

- **The load:** `load` puts a file with the folders above it, and `loadDir` a folder. Call them before the script runs: they report no change.
- **The save:** `changed` gets the path of each change, with no leading `/`: the close or the `ztcl::file sync` of a written file, a new folder, a delete, and both names of a rename, with each path below a renamed folder. `get` then gives the data of the path, or null when it is gone. `each` gives each file and folder, for a save of the whole tree. ztcl calls no API of a browser: the program keeps the data, for example in IndexedDB.
- **The time:** `now` gives the time of a change in seconds. With no `now`, each time is 0, so a run with the same input gives the same tree.
- **The memory:** the bytes of the files come from the allocator of the interpreter, so they count in `Interp.mem_limit`. A write past the limit gives `POSIX ENOSPC`.
- **The end:** the file system ends with the interpreter. A child interp shares the root of its parent. A thread gets no root folder.

## Zip mounts

A zip archive in the memory of your program is a read-only folder for scripts. Turn on `embedded` for reads of the mounts only, or `file` for the mounts and the root folder:

```zig
try it.allow(@intFromEnum(ztcl.interp.Capability.embedded));
try ztcl.vfs.mountBytes(&it, "app", "", zip_bytes);
_ = try it.eval("source //zipfs:/app/main.tcl");
```

`mountBytes` reads the central directory and keeps a slice of `zip_bytes`, so the bytes must stay alive until the interpreter ends. A mount of your program has an empty file name, and `zipfs unmount` of it is an error. A child interp starts with no mounts. [Build a program](build.md) has the commands.

## C and iOS

`include/ztcl.h` is a C API for a native app. `zig build embed` writes `zig-out/lib/libztcl-embed.a` for this computer, and `zig build ios` writes it for iOS devices and for the arm64 and x86-64 simulators, in `zig-out/lib/ios/TARGET/`. Both write `zig-out/include/ztcl.h`. The iOS build needs Xcode: set `DEVELOPER_DIR` when `xcode-select` points to the command line tools.

```c
#include "ztcl.h"

static void out(void *ctx, const char *bytes, size_t len) { fwrite(bytes, 1, len, stdout); }

ztcl *h = ztcl_new();
ztcl_set_output(h, out, NULL);
ztcl_set_compute_limit(h, 10000000);
if (ztcl_eval(h, "puts [expr {6*7}]", 17) != 0) fprintf(stderr, "%s\n", ztcl_result(h, NULL));
ztcl_delete(h);
```

The interpreter has one capability, `clock`, which `ztcl_deny(h, "clock", 5)` turns off. No command reaches the files, the network, the processes, or the environment of the device, and `puts` goes to the function of `ztcl_set_output`. `puts stderr` goes to the function of `ztcl_set_error_output`, or to the function of `ztcl_set_output` when there is none. A handle is for one thread at a time.

An iOS build has no JIT, so `ztcl_has_jit()` gives 0 and each proc runs in the interpreter. An App Store app cannot map memory that is both written and run. The iOS build also has no `ztcl::vt`: libghostty-vt needs the iOS SDK when the build is configured.

`ztcl_wasm_guard_pages()` turns on guard pages for the memories of WebAssembly in the process. Each memory then gets a reservation of 8 GiB of address space, and the pages past its size have no access. The JIT code of WebAssembly needs no bounds check on a load, and on x86-64 also on a store. A handler of SIGSEGV and SIGBUS makes an access past the end a trap, and it sends each other fault to the handler that was there before. Guard pages are off by default, so the library installs no signal handler of its own. The `ztcl` program turns them on. They exist on Linux on x86-64 and arm64, and on arm64 macOS; elsewhere the call gives 0. Call it before the first module: a memory made before the call keeps its bounds checks. The memory count of a memory is the same with guard pages on and off.

The Go binding of this API is `bindings/go/ztcl`, and the Rust binding is the crate `bindings/rust/ztcl`. Both link `libztcl-embed.a`:

```go
in, _ := ztcl.New()
defer in.Close()
in.SetOutput(os.Stdout)
r, err := in.Eval("expr {6*7}")
```

```rust
let mut it = ztcl::Interp::new()?;
it.set_output(Some(Box::new(std::io::stdout())));
let r = it.eval("expr {6*7}")?;
```

Give cgo the folders with `CGO_CFLAGS=-I$PWD/zig-out/include CGO_LDFLAGS=-L$PWD/zig-out/lib`, and cargo the folder of the library with `ZTCL_LIB_DIR=$PWD/zig-out/lib`.

A host command is a function of the app that a script calls. `ztcl_register` makes one: the function gets the words of each call, sets the result with `ztcl_set_result`, and gives 0, or 1 for an error with that text as its message. It can call `ztcl_eval`. `ztcl_set_var` and `ztcl_get_var` set and read a variable, and `ztcl_error_info` gives the trace of the last error.

```c
static int twice(void *ctx, ztcl *h, size_t argc, const char *const *argv, const size_t *lens) {
    char buf[32];
    if (argc != 2) { ztcl_set_result(h, "wrong # args: should be \"twice n\"", 33); return 1; }
    snprintf(buf, sizeof buf, "%ld", 2 * strtol(argv[1], NULL, 10));
    ztcl_set_result(h, buf, strlen(buf));
    return 0;
}

ztcl_register(h, "twice", 5, twice, NULL);
ztcl_eval(h, "twice 21", 8);   /* the result is 42 */
```

In Go, `Register` takes a `func(args []string) (string, error)`, and in Rust `register` takes a boxed closure that gives a `Result<String, Error>`. `SetVar`, `GetVar`, and `ErrorInfo` (`set_var`, `get_var`, and `error_info`) are the other functions.

bindgen writes `include/ztcl.h` and both bindings from the model of the API, `src/api/ztcl.zig`, with the templates of `tools/bindgen/templates/`. Change the model or a template, then run `zig build bindgen`. `./dev check run bindings` runs the tests of the C API and of both bindings.

`tests/ios-sim.tcl` builds `tests/ios/smoke.c` against the simulator library and runs it in an iOS Simulator.

## WebAssembly

`zig build wasm` makes `zig-out/lib/ztcl.wasm`. It exports a small C ABI:

| Export | Use |
|---|---|
| `ztcl_new`, `ztcl_delete` | Make and free an interpreter. |
| `ztcl_alloc`, `ztcl_free` | Manage memory for script text. |
| `ztcl_eval(h, ptr, len)` | Runs a script. Returns 0 or 1. |
| `ztcl_result_ptr`, `ztcl_result_len` | The result or the error message. |
| `ztcl_output_ptr`, `ztcl_output_len`, `ztcl_output_clear` | The text of `puts`. |
| `ztcl_set_compute_limit`, `ztcl_set_mem_limit` | The limits. |
| `ztcl_set_child_heap(h, 1)` | Each later child of `interp create` gets a heap of its own, so its count of `interp limit memory` is exact. |
| `ztcl_set_gc_stress(h, n)` | A test mode: a collection at each Nth safe point. |

The result pointer is valid until the next `ztcl_eval`. The build reclaims memory while a script runs. A long loop in a native command other than `catch`, `try`, `eval`, `uplevel`, `apply`, `namespace eval`, or a method, for example the body of `lmap`, holds its garbage until that command ends. The memory limit still stops it.

[WebAssembly](webassembly.md) has the JS module `web/ztcl.mjs` and examples for the browser and Node.js. `tests/web/wasm-smoke.tcl` is a minimal example of the raw exports in a browser. `tests/web/wasm-mem.mjs` checks the memory in Node.js or in a browser.

### Run modules in Zig, with no script

A program that needs no Tcl takes the engine alone. It is the module `wasm` of the package, and it brings no file system, no WASI, and no script commands: the program gives each import itself.

```zig
// build.zig
const dep = b.dependency("ztcl", .{ .target = target, .optimize = optimize, .@"engine-only" = true });
exe.root_module.addImport("wasm", dep.module("wasm"));
```

With `engine-only` the build does not fetch the terminal library that the module `ztcl` needs.

```zig
const wasm = @import("wasm");

var diag: wasm.Diag = .{};
const m = try wasm.decode(gpa, bytes, &diag); // the text of an error is in diag.msg
defer m.deinit();
var store: wasm.Store = .init(gpa);
store.fixUnits();
defer store.deinit();
const log = try store.addHost(m.types[m.imports[0].desc.func], .{ .ctx = null, .call = hostLog });
const inst = try store.instantiate(m, &.{.{ .func = log }});
var result: [1]u64 = undefined; // one slot of 64 bits for each value
try store.invoke(inst.exportOf("run").?.func, &.{7}, &result);
```

- **The memory:** `Store.grow_hook` gets a function that is asked before each new memory or table and before each growth of a memory, a table, or the stack. It gets the bytes that come on top, so the program keeps the sum. With `false`, `memory.grow` gives -1. The bytes of a memory with guard pages do not come from the allocator: set `GrowHook.charge` too, which counts them.
- **The decode:** `decode` asks no hook. Give it an allocator with a limit, and check the length of the file before, when the module is not your own.
- **A module that does not come back:** `Store.more_units` gets a function that gives the next part of the compute units, or 0 to end the call with `error.ComputeLimit`. Set `Store.units.*` to 0 first, so that the first call asks too. The function can read a flag that another thread sets, so a loop that calls nothing ends as well, and so does `memory.atomic.wait32` or `wait64`, which asks each 50 ms. A store with `more_units` interprets, and does not use the JIT.
- **Threads:** one thread at a time uses a store and its instances.
