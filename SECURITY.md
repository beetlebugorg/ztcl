# Security

ztcl is experimental, and this version is a beta. Do not use it as the only barrier around hostile scripts. To report a vulnerability, see [Report a vulnerability](#report-a-vulnerability).

In short:

- A script gets no host access by default. The embedder turns on each capability by name.
- The compute limit, the memory limit, the nesting limits, and the native stack limit stop a script. A new interpreter of the library has no compute limit and no memory limit, so the embedder must set them.
- `exec`, `launch`, and `cext` are not sandboxed. A program that `exec` starts has the full power of the user.
- An isolated thread adds the sandbox of the system (`process`) or a Linux guest (`vm`).
- The JIT is on by default, so a script shapes machine code.

## The trust boundary

The embedder is the program that creates the interpreter: the `ztcl` program, a Zig program, a C program on libztcl, or a web page. The embedder is trusted. These are not trusted:

- A script.
- A WebAssembly module that a script runs with `ztcl::wasm`.
- A program in a guest of `ztcl::vm`, and the code of an isolated thread.

A program that `exec` starts is outside this model. It runs with the full power of the user.

With no capability on, a script can never do these things:

- Open, read, write, or list a file of the host.
- Open a socket, or resolve a host name.
- Start a process, or load a C library.
- Read the clock, a timer, the environment, or the entropy of the system.
- Create a thread, a child interpreter, or a guest.

The only output of a script is `puts`, and it goes to a callback of the embedder. With no capability on, the output depends only on the script, its inputs, and the noise seed.

The embedder turns on each capability by name: `--allow NAME,NAME` in the `ztcl` program, or `Interp.allow` in Zig. The embedder also sets the limits.

## Capabilities

Each capability is off in a new interpreter, in the library, in the WebAssembly build, and in the `ztcl` program. A child interpreter never has more capabilities than its parent. A safe child has the commands of the safe interpreter of Tcl, each one only when its parent has the capability of the command: the visible ones (such as `chan`, `clock`, and `interp`) and the hidden ones (such as `exec`, `open`, and `file`), which `interp expose` gives to it. With `interp create -safe -strict` or `Interp.safe_strict`, each command of a capability is hidden. The property test `captree` (`src/captree_tests.zig`) checks the rule on random trees of interpreters: `zig build captree -Dcaptree-seeds=N`. The names are the names of `--allow` and of `Interp.Capability` (`src/interp/interp.zig`). The docs build checks that this table has each name of that enum.

| Capability | What it adds | Default |
|---|---|---|
| `package` | The full `package` command: `package require` of Tcl packages from `auto_path`. | Off. A build with modules has a small `package` that loads only the built-in modules from memory. |
| `interp` | `interp create` and child interpreters. | Off |
| `clock` | `clock`, `time`, and `timerate`. The time comes from a callback of the embedder. | Off |
| `channels` | `open`, `source`, `read`, `gets`, `puts` to a channel, `chan`, and the other channel commands. `open` and `source` reach files. | Off |
| `file` | `file`, `glob`, `cd`, and `pwd`. | Off |
| `embedded` | Reads of the zip mounts of a program of `ztcl build` (`//zipfs:/`). A path outside a mount is an error. | Off |
| `event` | `after`, `vwait`, `update`, and `fileevent`. | Off |
| `socket` | `socket`, inside the network policy of the embedder. A rule of `in:` of the policy only lets peers of its range connect to a server of the script: it allows no connection out and no DNS answer in its range. A rule of `dns:` only lets `ztcl::dns resolve` ask for the addresses of its names: it allows no connection, and no address of an answer goes into the policy. The names of the lookups leave the machine, so `dns:*` lets a script send data out ([the network policy](docs/language.md)). | Off. The policy is `loopback` when it is on. |
| `exec` | `exec`, `pid`, command pipelines, and `ztcl::pty`. Not sandboxed. | Off |
| `random` | Entropy of the system for `random_get` of the WASI imports of `ztcl::wasm`. | Off |
| `env` | The name of the host for `info hostname`, and `ztcl::win::folder` on Windows. | Off |
| `sqlite` | The name is kept for SQLite and its module `ztcl::sqlite` ([#1218](https://github.com/beetlebugorg/ztcl/issues/1218)). No release has SQLite yet, so this capability turns on no command. | Off |
| `thread` | `thread::*`, `tsv::*`, and `tpool::*`. | Off |
| `launch` | `ztcl::open`: a URL or a file in the default app of the host. The app is not sandboxed. | Off |
| `registry` | `ztcl::win::registry`, for the keys of a list only. | Off |
| `credential` | `ztcl::win::credential`, for the services of a list only. | Off |
| `keychain` | `ztcl::mac::keychain`, for the services of a list only. | Off |
| `defaults` | `ztcl::mac::defaults`, for the domains of a list only. | Off |
| `notify` | `ztcl::notify`: a notification of the system. | Off |
| `service` | `ztcl::service`: messages to the service manager of the process, on the socket of `NOTIFY_SOCKET` only. | Off |
| `device` | `ztcl::device`: the vibration, the haptics, the battery, and the network state of a phone, from the host of the embedder. | Off |
| `location` | `ztcl::location`: the position of a phone, from the host of the embedder. The user's permission of the OS comes first. | Off |
| `sensors` | `ztcl::motion`: the accelerometer, the gyroscope, the rotation, and the heading of a phone, from the host of the embedder. | Off |
| `audio` | `ztcl::audio`: the sounds and the audio session of a phone, from the host of the embedder, and the audio engine, whose device `offline` reaches no host. A sound file also needs `channels`. | Off |
| `tui` | `tui::`: widgets of Tk in a grid of cells. The real terminal of a later stage reads the keys and writes the terminal of the process. | Off |
| `sysinfo` | `ztcl::sysinfo`: the numbers of the host, read only: the processors, the memory, the processes, the disks, the network, the GPUs, and the battery. The list of processes shows the names and the command lines of the other programs of the user. | Off |
| `signal` | `ztcl::sysinfo signal` and `nice`: a signal to a process, or a new priority for it. The OS decides which processes the user can reach, so a script can end each program of the user. Not sandboxed. | Off |
| `vm` | `ztcl::vm`, `exec -isolation vm`, and `thread::create -isolation vm`. | Off |
| `vm_downgrade` | `-allow-downgrade` of `ztcl::vm image install` and `image fetch`. | Off |
| `cext` | `load` of Tcl C packages, in a build with `-Dcext`. The code of a package is not sandboxed. | Off |
| `meter` | `ztcl::meter`, `ztcl::gc`, and `-meter` of `thread::create` and `interp create`. The counts of time make a script nondeterministic. | Off |

[Limits and capabilities](docs/limits.md#capabilities) has the policy of the host for each capability, and [Embed in Zig](docs/embedding.md#capabilities) has the data that each one needs.

These unit tests prove that the commands are absent by default:

- `the optional commands are absent by default` (`src/interp_tests.zig`): `interp`, `clock`, `file`, `open`, `socket`, `exec`, `after`, `source`, `load`, `ztcl::open`, `ztcl::notify`, and the commands of Windows and macOS.
- `socket accepts only loopback addresses by default` (`src/sockets_tests.zig`).
- `the default interpreter has no thread commands` (`src/thread_tests.zig`).
- `the default interpreter has no ztcl::meter` and `the default interpreter has no ztcl::gc` (`src/meter_tests.zig`).
- `vfs: zipfs is absent by default` (`src/vfs_tests.zig`).
- `ztcl::pty is absent without exec` (`src/pty_tests.zig`) and `ztcl::watch is absent without file` (`src/watch_tests.zig`).
- `cext: load needs the capability cext` (`src/cext/cext.zig`).
- `ztcl::vm: the capability, the jail of its paths, and the limits` (`src/vm_tests.zig`) and `ztcl::wasm::host: the family vm is absent by default` (`src/wasmrt/host_tests.zig`).
- `info hostname gives localhost with no capability` (`src/interp_tests.zig`).

## Limits

| Limit | What it bounds | Default |
|---|---|---|
| The compute limit | The CPU work of a script, in compute units. At the limit, the script stops, and `catch` cannot catch the error. | No limit in the library and in the `ztcl` program. `ztcl`: `--compute N`. Zig: `Interp.compute_limit`. |
| The memory limit | The heap of an interpreter and its children. The heap never goes above twice the limit. | No limit in the library. 2 GiB in the `ztcl` program. `ztcl`: `--mem BYTES`. Zig: `Interp.mem_limit`. |
| Nesting | 600 levels of calls and 2,000 levels of nested scripts. | Zig: `Interp.max_depth` and `Interp.max_nest`. |
| The native stack | 5 MiB of native stack for nested scripts, so that a deep script stops with an error before the stack ends. | Zig: `Interp.max_native`. |
| The channel limit | The open descriptors of a child interpreter and its own children together. Without it, one child can take each descriptor of the process. | 64 for a safe child, and no limit for another child or the root. [`interp limit PATH channels`](docs/limits.md). |
| Threads | 8 threads, 256 MiB for each thread, and 1 GiB for the group. | [Threads](docs/threads.md#the-capability-and-the-limits) |

[Limits and capabilities](docs/limits.md) defines a compute unit. [The CPU time of a compute unit](#the-cpu-time-of-a-compute-unit) gives the bound on the work of one compute unit.

The memory limit has these rules:

- The counter of the heap refuses each request above the hard cap, so a command that builds a large result stops before the allocation.
- Each command and each loop pass checks the limit itself, so one command can go above the limit by at most the limit.
- A memory error can leave live data above the limit. The next top-level eval then runs with only the hard cap until a collection brings the count below the limit.
- With the collector on, the place of the error can differ between two runs. A collection runs only at a safe point. If it cannot run, no block is freed, and the limit still stops the script.

## Isolation levels

`thread::create -isolation LEVEL` runs a thread at one of three levels. [Isolated threads](docs/isolation.md) has the details of each system.

| Threat | `interp` (default) | `process` | `vm` |
|---|---|---|---|
| A script uses a capability that it does not have | The command does not exist. | The command does not exist. | The command does not exist. |
| A script uses too much CPU or memory | The limits of the thread stop it. | The limits of the thread. The system also limits the memory of the child. | The limits of the thread, and the memory of the guest. |
| A script finds a fault in ztcl, such as a memory error | The fault is in the process of the embedder. | The fault stays in the child process, in the sandbox of the system. | The fault stays in the guest. |
| A C package (`cext`) | It runs with the rights of the process. | It runs in the child, in the sandbox of the system. | Not checked for this level. |
| A program of `exec` | It has the full power of the user. | It runs in the sandbox of the system. A service outside the sandbox can still do work for it. | The thread has no `exec`. |
| A fault in the kernel of the host | No sandbox of the system. | The sandbox depends on the kernel of the host. | The guest has its own kernel. A fault in the hypervisor or in the monitor of ztcl reaches the host. |

At each level, a script that a thread sends to the parent runs in the parent with all of the power of the parent. A thread of `thread::create -caps LIST` with no `thread` in LIST has no `thread::send`. See [Sends back to the parent](docs/isolation.md#sends-back-to-the-parent).

## Known limits

- **`exec` is not sandboxed.** A process from `exec` runs outside the root folder and outside each limit, with the full power of the user. Turn it on only for scripts that you trust as much as the user account. `launch` and `cext` also run code outside the sandbox. See [the rules of `exec`](#the-rules-of-exec).
- **Host mode reaches the real paths.** The `ztcl` program uses the real paths of the host for `file` and the channels, as tclsh does, with symlinks followed. `--root DIR` keeps them inside one folder. An embedder gets a root folder unless it turns on host mode with `fsroot.setHost`.
- **A wait uses no compute units.** The compute limit counts work. A wait for a program of `exec`, for a guest of `ztcl::vm exec`, for a read on a channel or a socket, or in `vwait` uses no compute units, so the compute limit does not end it. Use `--exec-timeout MS`, the `-timeout` of `ztcl::vm exec`, or a cancel from the embedder (`interp cancel`, `Interp.cancelEval`).
- **The JIT is on by default.** The JIT compiles bytecode that a script shapes into machine code, so it adds attack surface. It is on when the build and the system have it. `--no-jit`, `Interp.disableJit`, or a build with `-Djit=false` turns it off. `ztcl::wasm` also compiles a module to machine code on x86-64 Linux and macOS, and `ztcl::wasm jit 0` turns that off.
- **A thread with no safe point delays a stop.** A stop or a cancel from another thread sets a flag that the target reads at its next safe point. Set a compute limit for each thread of an untrusted script.
- **A sandbox of a `process` thread has gaps.** On Linux, Landlock does not control a connection to a UNIX socket with a path. On macOS, the profile of a thread with `exec` allows Mach services. On Windows, `-files host` runs the child with no AppContainer. [Isolated threads](docs/isolation.md#programs-in-an-isolated-thread) has the details.
- **A guest can reach the host on purpose.** A guest with `-net nat` reaches the host addresses that the network policy permits. A `-share` or a `-disk` with `rw` lets the guest change those files. See [Linux guests](docs/vm.md#the-security-model).
- **`ztcl debug --mcp` runs the scripts of its client.** The tools run with the capabilities and the limits of the command line. Treat the MCP client as trusted.
- **The web page is the embedder of the WebAssembly build.** The page grants each group of `web::` with `allow` in `ztcl-host.wasm`. See [Web APIs](docs/web/README.md).

## The JIT

The verifier checks each bytecode before a compile. No page is writable and executable at once, no value of a script is an immediate operand, and the compute limit and the memory limit hold in machine code. See [the JIT plan](docs/dev/jit.md#security).

Tests check each security rule of the JIT:

- `tools/jit/jit-scan.tcl` searches the machine code for the constants of a script, checks the bounds and the JIT memory limit, and checks that no mapping is writable and executable after a test file.
- Unit tests check the entry checks of `jit.enter`, the size of the JIT frame, code with no absolute address, and the free of the region.
- `zig build jit-fuzz` compares random programs in the interpreter and in the JIT, and fuzzes the assembler and the verifier.
- The stress modes of `--jit-stress` force the rare paths of the compiler.

## Threads

The capability `thread` is off by default, and only the embedder can turn it on. A child interpreter never has it. Each thread has its own compute limit and memory limit, and the group has `max_threads`, `total_compute`, and `total_mem` (see [threads](docs/threads.md#the-capability-and-the-limits)). A thread that passes a limit stops alone. A stop or a cancel from another thread sets a flag and stores zero in the memory limit of the target, so the next safe point of the target sees it. The host stops and joins each thread when it ends. No value crosses threads by pointer. `tools/tsan/tsan.tcl` runs the thread tests under ThreadSanitizer.

## The rules of `exec`

`exec` is not sandboxed, but these rules hold for each program that it starts:

- Before any process starts, the first word of each program becomes one full host path. A word with a `/` must be a full path. It names a host file, and `exec` does not look below the root folder for it. A bare name goes through the `PATH` of `exec_host.env`, or `/usr/bin:/bin` with no `PATH`. An empty or relative entry of that `PATH` is an error, `ZTCL EXEC PATH`.
- Each symlink, `.`, and `..` of the path is resolved on the host. The allowlist check uses that path, and the child runs only that path with `execve`. The child does no search of its own.
- An entry of `exec_host.allow` with a `/` matches each word that resolves to the same host file. An entry with no `/` matches only that bare word, and the program is the `PATH` match of the embedder.
- A file below the root folder never runs from `exec_host.allow`, also when a `PATH` entry, a symlink, or a bind mount leads to it. The check compares the device and inode of each folder of the resolved path with the root.
- `exec_host.allow_root` lists files below the root folder by their path in the root, for example `/tool`. Only a listed file below the root runs. A script with `file` can write each listed file, so each entry lets the script run its own code.
- Each pipeline is one process tree. On Linux the tree is a cgroup below the cgroup of the embedder, when the embedder can make one. Each child joins the cgroup before `execve`, so each descendant is in it, also after `setsid` or a double fork. At the time limit, at a memory error of the output, at a failed start, and when the interpreter ends, a write to `cgroup.kill` kills each process of the tree. A tree that still has a process after its programs end stays on a list until it is empty, so the time limit and the end of the interpreter also reach it.
- With no cgroup, the kill sends SIGSTOP to the process group, to each program, and to each process that a scan of /proc finds below them, until a scan finds no new process. Then each one gets SIGKILL. A process whose parent ended before the kill is no longer below the pipeline. Without a cgroup, a double fork can leave a process that this kill does not find.
- A program has the power of the user, so it can still leave the tree on purpose, for example with a write to a cgroup file of the user or a request to a service manager.
- On arm64 macOS, the tree is the process group plus a scan of the descendants of each program at each wait and at the kill, with the same limit as the Linux scan. On x86-64 Windows, the tree is a job object with JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: each process starts suspended, joins the job, and then resumes, so each process that it starts is in the job too, and `TerminateJobObject` kills the tree. A bare name on Windows goes through the `PATH` and `PATHEXT` of `exec_host.env`, and a `.bat` or `.cmd` file is refused, because `cmd.exe` reads its arguments with other rules. See [Run programs](docs/processes.md#platforms).

## The CPU time of a compute unit

One compute unit is one command, one loop pass, or one guard of the bytecode. A command that does more work uses more compute units. So the CPU time of a script is at most the compute limit times a bound on the work of one compute unit. The bound has two parts:

- A command that reads or makes a value does work that grows with the size of the value. The memory limit bounds that size. For example, `string length` of a large string uses one compute unit.
- Work that grows with a table, with the count of compares, or with the product of two sizes uses more compute units, by the rule below. The commands in the table use the rule.

The rule for a command whose work grows with a table, a list, or its result: it uses one compute unit for each 4,096 units of that work. One byte is one unit. One entry of a table, one element of a list, and one compare of a sort are 64 units each. A command pays for its work before it does the work when it knows the size. These commands use the rule:

| Command | The work it pays for |
|---|---|
| `info commands`, `info procs`, `info functions` | Each command of the table. |
| `info vars`, `info globals`, `info locals` | Each variable of the frame. |
| `namespace delete` | Each namespace, each command, and each global variable. |
| `namespace forget`, `namespace import`, `namespace children`, a call of an ensemble with no map | Each command or namespace of the table, and each export pattern that it tests. |
| `rename` to the empty name, the destroy of an object | Each command of the table, and each object. |
| `interp delete`, `interp aliases` | Each command of each interpreter that it scans. |
| `array get`, `array names`, `array unset` with a pattern | Each element of the array. |
| `lsort` of n keys | n times the base 2 logarithm of n compares. |
| `string repeat`, `lrepeat` | Each byte or element of the result. |
| `string first`, `string last` | The needle length for each position that it compares. |
| `string map` | The key length for each compare of a key. |
| `trace add`, `trace remove`, and each run of the traces of a variable or a command | Each trace of the list. |
| The commands of `ztcl::tensor` | Each element operation by its kind, from 16 units for a multiply-add of a matmul to 6,144 units for `pow` ([the table](docs/modules/tensor.md#the-compute-cost)). The read of a tensor from its string form pays one entry for each element. |
| `file delete -force`, `file copy` of a folder | Each entry of the tree: the units of one entry and one unit for each byte of its path. `file copy` also pays one entry for each folder of the target path that it checks. |

`file delete -force` and `file copy` walk a tree with a list of folders on the heap. They use no native stack for each level, so a deep tree is safe in a coroutine, and the memory limit counts the list. A walk stops with the error `ZTCL TREE DEPTH` at 2048 folder levels below the path that the script gives. `file copy` gives the error `POSIX EINVAL` before it copies when the target is the source folder or a folder below it. The check compares the device and inode of each folder of the target path with the source, so a second name of the source also fails.

A glob pattern in these commands pays for the pattern length times the string length, as in `string match`. A regular expression uses one compute unit for each 32 compute units of its matcher. An operation on big integers uses compute units by the square of its size.

Two lookups have a fixed cost. After each change of the command table, the guard of the bytecode does one lookup for each inlined command name. A frame with 32 or more variables has a hash index, so a search of the frame does not read each variable.

A collection of the collector reads the live blocks. The next collection waits until the heap grows to twice the live bytes. So the work of the collector is linear in the bytes that the script allocates.

Some commands test each key or character against a set. A table makes each test one lookup, so the work is linear in both sizes:

- `dict remove`, `dict replace`, `dict update`, and `dict with` make one table of the keys for all the keys that they edit.
- `split` tests each byte in a bitmap of the 256 bytes.
- `string trim`, `string trimleft`, and `string trimright` test each code point in a bitmap of the code points below 256, or in a hash table for the others. A long probe of the hash table uses one compute unit for each 64 slots, as in the table of a dict.

## Report a vulnerability

Send a private report through the GitHub **Security** tab of [beetlebugorg/ztcl](https://github.com/beetlebugorg/ztcl/security/advisories/new). Do not file a public issue.

You can also write to [opensource@beetlebug.org](mailto:opensource@beetlebug.org). Put "security" in the subject.

Include these items:

- The smallest script that shows the problem.
- The output of `ztcl --version`, and the system and the CPU.
- The command line or the embedder code: the capabilities, the limits, the root folder, and the isolation level.
- What happened, and what you expected.

The docs site publishes this file, `SECURITY.md` of the repository, as its [Security](https://beetlebug.org/ztcl/security/) page.
