# Threads

The capability `thread` adds the commands of the Tcl Thread package: `thread::*`, `tsv::*`, `tpool::*`, and the mutexes and conditions of `thread::mutex`, `thread::rwmutex`, and `thread::cond`. The embedder turns it on and sets its limits. This page has the model, the limits, and the differences from the Thread package. [References](references/thread.md) lists the manual pages that the commands follow.

## Example

```tcl
set ids {}
for {set i 0} {$i < 4} {incr i} {
    lappend ids [thread::create -joinable [format {
        set sum 0
        for {set k 0} {$k < 1000000} {incr k} { incr sum %d }
        tsv::incr totals all $sum
    } $i]]
}
foreach id $ids { thread::join $id }
puts [tsv::get totals all]
```

<!-- console: threads.tcl -->
```console
$ ztcl --allow thread threads.tcl
6000000
```

## Speed

Each benchmark of `bench/` is as fast as `tclsh` 8.6.16 with Thread 2.8.11, or faster. Wall time in milliseconds, best of 5 runs, on a 4-core Intel Core i7-6700K.

| Benchmark | ztcl | tclsh 8.6.16 |
|---|---|---|
| `thread_map.tcl`: 1,000,000 integers in 8 parts | 99 | 305 |
| `thread_pipe.tcl`: 4 stages, 100,000 messages | 605 | 706 |
| `thread_tsv.tcl`: 8 threads, 100,000 `tsv::incr` each, 8 elements | 1214 | 3276 |
| `thread_tpool.tcl`: 8 workers, 100,000 jobs | 466 | 639 |

## The model

- Each thread has one interpreter, and the threads share no interpreter data. Each thread has its own heap, collector, JIT state, event loop, channels, and child interpreters.
- No value crosses threads by pointer. A message, a result, and each value of `tsv` and `tpool` cross as a deep copy.
- The host interpreter is the main thread of a group. Each thread that a script makes joins the group of its creator. The group has the registry of the threads, the shared variables, the pools, the mutexes, and the conditions. Two hosts have two groups, and a script of one group cannot name a thread of the other.
- A thread id has the form `tid0x` and a hex counter, for example `tid0x2`. The id has no address.

## The capability and the limits

`Interp.allow` with `Capability.thread` turns on the commands. The `ztcl` program flag is `--allow thread`. The embedder sets `Interp.thread_limits` before the call:

| Field | Default | What it limits |
|---|---|---|
| `max_threads` | 256, 100 in the wasm build | The threads at the level `interp` that run at one time, the workers of the pools included. The main thread does not count. In the wasm build each thread has a stack of 8 MB in a memory of at most 2 GB, which holds about 115 threads. |
| `max_process` | 32 | The threads at the level `process` that run at one time. |
| `max_vm` | 4 | The threads at the level `vm` that run at one time. |
| `compute_limit` | the compute limit of the host | The compute units of one thread. |
| `mem_limit` | 256 MiB | The bytes of the heap of one thread. |
| `total_compute` | no limit | The compute units of all threads together. |
| `total_mem` | 1 GiB | The bytes of all threads together, with the shared variables, the queues, and the JIT data of the threads. |
| `max_queue` | 10,000 | The messages that wait in the queue of one thread. |

- Each isolation level has its own count limit, because one unit of each level costs a different amount. On Windows (32 GB of memory, a fast build), one thread at the level `interp` starts in 0.8 ms and adds 0.6 MB to the working set, and one thread at the level `process` starts in 40 ms and adds 10 MB, a child process. A thread at the level `interp` also commits its 32 MiB stack on Windows, so 256 threads commit 8.4 GB of the commit limit of the system. On Linux (a fast build), an idle thread at the level `interp` starts in 0.8 ms and adds 0.58 MB of memory: 0.43 MB of it is the heap of its interpreter. The heap of all threads has its own limit, `total_mem`, and the count limits cover the rest: the stacks, the objects of the system, and the child processes. A `thread::create` past the limit of its level gives "too many threads at the level LEVEL: the limit is N (flag FLAG)" with the code `THREAD LIMIT LEVEL`.
- The flags of the limits are the same in each program that embeds ztcl: `--threads N` (the level `interp`), `--threads-process N`, `--threads-vm N`, `--thread-compute N`, `--thread-mem BYTES`, `--threads-compute N`, and `--threads-mem BYTES`. An embedder reads them with `ztcl.limitflags.parse` and shows `ztcl.limitflags.usage` in its help. A script has no command that raises a limit: `-compute` and `-memory` of `thread::create` only lower the limits of the new thread.
- A new thread gets its compute limit from `total_compute` at its start, and the compute units that it did not use go back at its end. So the sum of the compute units of the threads is at most `total_compute`.
- The allocator of a thread adds each byte to an atomic count of the group. When the count passes `total_mem`, the allocation fails, and the thread stops with an error.
- A thread that passes a limit stops alone. The other threads and the host keep running. The error goes to the joiner, to the procedure of `thread::errorproc`, or to the output.
- A new thread has the capabilities of its creator, the JIT options of its creator, and the collector settings of its creator (`gc_on` and the stress mode). A child interpreter of a thread has no `thread` capability.
- The allocator of the embedder must be safe for threads. The output callback runs under a lock of the group, so the callback needs no lock of its own.

With the capability on, a script is not deterministic: the order of the events of two threads depends on the system.

## Messages

A message is a script, a result, or a job. The sender copies each value into a neutral form in the memory of the group. The form keeps the kind of a value: an integer, a double, a string, or a list of such values. So a list of numbers stays a list of numbers, and the receiver does no parse. The receiver copies the neutral form into its own heap on its own thread. Only the owner thread of a heap allocates from it.

A list deeper than 200 levels crosses as its string form. The copy then needs no deep recursion.

ztcl has no frozen, read-only form of a value that two threads share, so a large message costs one copy at each end.

## The thread commands

| Command | ztcl behavior |
|---|---|
| `thread::create ?-joinable? ?-preserved? ?-isolation LEVEL? ?-files host\|root? ?-write PATHS? ?-caps LIST? ?-compute UNITS? ?-memory BYTES? ?-stack BYTES? ?-meter NAME? ?SCRIPT?` | Starts a thread and waits until its interpreter exists. With no script, the thread runs `thread::wait`. Without `thread::wait`, the thread ends at the end of its script. `-compute` caps the compute units of the thread below the limit of the group. `-memory` caps the heap bytes of the thread below the limit of the group and below the limit of its creator, at each isolation level. `-stack` sets the native stack of a thread of the level `interp`, from 256 KiB to 64 MiB, or to 8 MiB on WebAssembly (default 8 MiB); its nested scripts can use half of it. `-meter` counts the thread in a meter of [`ztcl::meter`](modules/meter.md), with the capability `meter`. `-caps` gives the thread only the listed capabilities, each one a capability of its creator. A thread with no `thread` in its list has no `thread::*` and `tsv::*` commands, also at the level `process`: it gets messages and answers them, and it cannot send a script to another thread. `-write PATHS` is for a `process` thread with `exec` and `-files host`: the thread and its programs can change only the files below the listed paths, on Linux and macOS. [Isolated threads](isolation.md#programs-in-an-isolated-thread) has the rules. |
| `thread::send ?-async? ?-head? ID SCRIPT ?VARNAME?` | Queues the script at the target, or at the head with `-head`. Without `-async`, the sender waits for the result. While it waits, it runs the scripts that other threads send to it, so two threads that send to each other do not deadlock. With `varname`, the result goes to the variable, and the command gives the return code. With `-async` and `varname`, the variable gets the result later, in the event loop of the sender. A send to the own thread runs the script at once. A script that ends with `return x` gives the code 2 (`-code 0 -level 1`), as in tclsh with the package Thread, so at the top level of a file `thread::send $t {return x}` ends the file. Use `set x`, or `catch` around the send. | A send to an id with no thread gives `thread "tid0x9" does not exist`. A send that waits gives `target thread died` when its target ends first.
| `thread::broadcast SCRIPT` | Sends the script with `-async` to each other thread. |
| `thread::wait` | Runs the event loop of the thread until a release ends it. In the main thread it returns when no other thread has work, as `vwait` decides below, so a script that ends with an idle thread ends. |
| `thread::preserve ?id?`, `thread::release ?-wait? ?id?` | Change the reference count. At zero or below, `thread::wait` returns and the thread ends. `-wait` waits for the end. |
| `thread::join ID` | Waits for the end of a joinable thread and gives its exit status. |
| `thread::id`, `thread::names`, `thread::exists id` | The own id, the ids of the running threads, and a test for one id. The workers of a pool of `tpool` are not in `thread::names`. |
| `thread::exit ?STATUS?` | Ends the thread. `catch` cannot catch it. The main thread gives an error. |
| `thread::cancel ?-unwind? ID ?RESULT?` | Stops the script of a thread at its next safe point. A cancel of a thread that runs no script has no effect, as in the Thread package, but `-unwind` ends a thread that runs no script. `-unwind` gives an error that `catch` cannot catch. The main thread cannot be the target. |
| `thread::unwind` | The same as `thread::release` for the own thread. |
| `thread::errorproc ?PROC?` | Sets the procedure that gets the errors of all threads: `proc id errorInfo`. It runs in the thread that set it. |
| `thread::configure ID ?OPTION? ?VALUE?` | `-eventmark N` makes `thread::send -async` wait while the queue of the target has N messages. `-unwindonerror bool` ends the thread after a send with an error. |
| `thread::eval ?-lock MUTEX? ARG ?ARG ...?` | Runs the script while it holds the mutex, or a mutex of the group. |
| `thread::transfer id channel`, `thread::detach channel`, `thread::attach channel` | Move a file or socket channel between threads. A server socket and a command pipeline stay with their thread. The move removes the `fileevent` handlers of the channel. The channel commands exist on Linux, macOS, and Windows. |

## The shared variables

`tsv` keeps arrays of the group. Each array has its own lock, so two threads that use two arrays do not wait for each other. The table of the arrays has a lock of its own, which a command holds only to find or make an array.

- A value of an element is in the neutral form. A list keeps its elements as a list, so `tsv::lappend`, `tsv::lpush` at the end, and `tsv::lpop` at the end take amortized constant time with no parse.
- The lock of an array is recursive for its thread. `tsv::lock array script` holds it while the script runs, and each `tsv` command of the script on that array runs in the same lock. The lock goes free when the script ends, also with an error.
- `tsv::object array element` gives a command that runs each `tsv` command on that element.
- The commands are `set`, `get`, `unset`, `exists`, `pop`, `move`, `names`, `incr`, `append`, `lappend`, `linsert`, `lreplace`, `llength`, `lindex`, `lrange`, `lsearch`, `lset`, `lpop`, `lpush`, `array set|get|names|size|reset`, `lock`, `object`, `handlers`, and the keyed lists `keylset`, `keylget`, `keylkeys`, and `keyldel`. `array bind` and the persistent storage handlers are absent.

## The thread pools

`tpool::create` makes a pool of worker threads. A worker is a thread of the group with its own interpreter. It runs `-initcmd` one time and then keeps its interpreter between jobs, so a proc of `-initcmd` compiles one time for each worker.

- `tpool::post` queues a job and starts a worker when no worker is idle and the pool has fewer than `-maxworkers`. `-nowait` queues the job and starts no worker when one exists. `-detached` keeps no result.
- `tpool::wait` waits until one job of the list is done and gives the done jobs. `tpool::cancel` removes jobs that did not start. `tpool::get` gives the result or the error of a done job and forgets the job.
- A worker with no job for `-idletime` seconds ends, down to `-minworkers` workers. It runs `-exitcmd` before its end.
- `tpool::suspend` stops the start of new jobs, and `tpool::resume` starts them again. `tpool::preserve` and `tpool::release` count the references. At zero, the pool ends its workers.
- The workers count in `max_threads`. A post that needs a worker when no thread is free waits for a free worker of the pool. With no worker at all, it gives an error.

## The mutexes and the conditions

`thread::mutex`, `thread::rwmutex`, and `thread::cond` give handles of the group (`mid0`, `wid0`, `cid0`). The three kinds count with one counter, so the second handle of a group is `mid1` or `wid1` whatever its kind. A handle is a name in a table of the group, so a bad name is an error and never a bad pointer.

- An exclusive mutex gives an error when its thread locks it again. `-recursive` allows that.
- A lock and a condition wait in slices of 50 ms. After each slice, the thread checks its stop flag. So a cancel, a teardown, or the end of the group stops a thread that waits.
- A mutex that a thread holds at its end goes free. Another thread then gets it.
- `destroy` of a mutex that a thread holds, or of a condition that a thread waits on, is an error.

## The event loop

The queue of a thread is a source of the event loop. `vwait`, `update`, and `thread::wait` run the scripts of the queue. A thread without the `event` capability has `thread::wait` and runs only its queue.

- A wait with no timer and no channel blocks on the condition of the queue. In the main thread, `vwait` blocks only when another thread has work: a message in its queue, a script that runs, a timer, or a channel with a handler. A thread that waits idle for a message cannot send one, so with only idle threads `vwait` gives the error of Tcl: `would wait forever`.
- A wait with channels polls the descriptors in slices of 10 ms and checks the queue between the slices.

## Stops, cancels, and teardown

A thread checks a stop flag at its safe points. Another thread sets the flag and then writes zero to `mem_limit` of the target interpreter. Each safe point of the interpreter and of the JIT code already compares the memory count with `mem_limit`, so the next safe point calls `Interp.memPoint`. There the target restores its limit and reads the flag. The fast path of the interpreter and of the JIT has no new check.

- The flag is atomic. The write of `mem_limit` is an aligned word that only the target restores. The other thread sets the flag and stores the zero under the lock of the worker. The target reads the flag and restores the limit under the same lock. So a cancel is never lost, and no zero store comes after a restore. `Interp.overLimit` compares a thread interpreter with the limit of its worker, so a memory check between the two steps gives no false error.
- A stop or a cancel also reaches a script that runs in a child interpreter, at the next safe point of the child. The root interpreter of the thread keeps a list of the interpreters that run, under a lock of its own, and the other thread stores a zero in `mem_limit` of each one. An interpreter leaves the list before it is freed.
- A thread deletes its own interpreter, the JIT code included, on its own thread after its script ends. So no JIT code of a thread runs when its interpreter goes.
- When the host ends (`deinit` or `reset`), the group sets the stop flag of each thread, wakes each wait, and joins each thread. A thread with no compute limit in a loop with no safe point can delay that. Set a compute limit for untrusted scripts.

## Isolated threads

[Isolated threads](isolation.md) compares the levels and the sandbox of each system, with a review list for the code of a parent. `thread::create -isolation process` runs the thread in a child process (ztcl#209). The child is the `ztcl` program with one interpreter, and it talks to the parent over the protocol of `docs/dev/isolation.md`: sealed frames on a socket pair. A crash, a memory error, or a bad C package in the child ends only the child.

```tcl
set t [thread::create -isolation process {proc sq x {expr {$x * $x}}; thread::wait}]
puts [thread::send $t {sq 12}]   ;# 144, from another process
```

- `thread::send`, `-async` with a variable, a send of the child to another thread, the errors with their codes, `thread::cancel`, `thread::release`, `thread::exit`, `thread::join`, `thread::names`, and `thread::errorproc` work as for a thread of the level `interp`. The values keep their kinds.
- The child gets the capabilities, the compute limit, and the memory limit of the thread, and the JIT when the creator has it on and the sandbox allows it. The clock and the event loop of the child are those of the `ztcl` program, when the creator has them.
- The files of the child are the root folder of the creator. A creator in host mode (the default of the `ztcl` program) with the `file` or channels capability gets `ZTCL ISOLATION HOSTFILES` from `thread::create -isolation process`: "give the thread a root folder, or pass -files host". Give the creator a root folder (`ztcl --root DIR`), or pass `-files host` to give the child the files of the host, with the other parts of the isolation in place: the child process, its limits, and its network and process limits. `-files host` from a creator with a root folder is an error, and so is `-files host` with no `-isolation process`. `-files root` is the default.
- A child that ends with no exit, for example a kill from outside, ends the thread: a send that waits gives `target thread died`, `thread::join` gives 1, and `thread::errorproc` gets the error.
- At the end of the group, a child that does not stop within 2 seconds gets SIGKILL.
- The `ztcl` program starts the child (`Interp.iso_runner`, which the `ztcl` program sets to itself). An embedder that is not the `ztcl` program sets `iso_runner` to a `ztcl` program, or gets `ZTCL ISOLATION RUNNER`.
- On macOS the child enters a sandbox (`sandbox_init`) before its first script. Its files are the root folder of the creator, all files of the user with `-files host`, or none without the `file` capability. Its network needs the `socket` capability. It cannot start a program or reach a Mach service. The parent ends a child whose physical footprint passes its memory limit by more than 128 MiB, the margin of the `ztcl` program itself.
- On Windows the child starts in an AppContainer and a Job Object. Its files are the root folder of the creator, or none without the `file` capability. Its network needs the `socket` capability. The job allows it one process, so `exec` fails, and ends it past its memory limit plus 64 MiB for the `ztcl` program.
- On Windows with `-files host`, the child runs with no AppContainer, because an AppContainer reaches no folder of the user. It keeps the Job Object (one process, the memory limit, a kill at the end of the group) and gets the token of the user with no privilege and with the group of the administrators for deny only. It gives up the limit of the network of the system: with the `socket` capability it reaches each address that the user can, and without it the interpreter still has no socket.
- On Linux the parent starts the child in new user, PID, mount, IPC, UTS, and cgroup namespaces, and in a new network namespace without the `socket` capability. The mount namespace has a new root with only a new `/proc`, the root folder of the creator at its real path, the zone data with `clock`, and `/etc/hosts` and `/etc/resolv.conf` with `socket`. The child is in a cgroup v2 group of its own under the delegated cgroup of the user (`ztcl-iso/`), with `memory.max` at its memory limit plus 64 MiB, `pids.max` 32, and `cpu.max` at one CPU. Before its first script it adds Landlock rules for the same files and a seccomp filter: it cannot start a program, mount a file system, or open a socket without `socket`. A kernel or a system with no unprivileged user namespaces, no mounts in them (the AppArmor limit of Ubuntu), no delegated cgroup with the cpu, memory, and pids controllers, or no Landlock gives `ZTCL ISOLATION LEVEL` with the name of the missing feature.
- In this version the level runs on Linux, macOS, and Windows. A thread that the child creates is not yet available in the child: it gives an error there.
- On Linux, macOS, and Windows, `thread::transfer` moves a file or a socket between the processes: from the parent to an isolated thread, back, and from one isolated thread to another through the parent. The descriptor and its buffered input move, and the channel keeps its name: the channels of a child have names in a range of their own. A channel in memory, a terminal, a server socket, and a command pipeline stay. A channel whose `thread::attach` fails in the other process stays detached there and closes at the end of the group. On Windows a file, a pipe, or a console moves with `DuplicateHandle`, and a socket to a child moves with `WSADuplicateSocketW`. The parent pulls a handle out of a child, which cannot open its parent.
- `tsv`, the mutexes, the conditions, and `thread::eval` work in the child on the arrays and the locks of the group. The parent runs each of these commands for the child (the broker), so each one costs a round trip between the processes. `tsv::lock` and `thread::eval` run their script in the child and hold the lock in the parent. A lock that the child holds at its end goes free. The levels `wasm`, `vm`, and `vm-confidential` give `ZTCL ISOLATION LEVEL`.

> [!WARNING]
> A send from the child to the parent runs in the parent with the power of the parent, as with any thread. The sandbox limits the child, and a script the child sends to the parent goes past it.

## Compiled code

A proc goes to a thread as its text in a script. Each thread compiles its own bytecode and its own JIT code.

The bytecode compiler inlines core commands such as `set` and `incr`. A command of the same name in a namespace stops the inline forms for the code that runs in that namespace, or in a namespace with that namespace in its path, because a call there finds that command first. The commands of `tsv` (`tsv::set`, `tsv::incr`, and the others) do not stop them. The cost of that rule: compiled code in the namespace `tsv`, for example a proc `tsv::helper` that calls `set`, runs the core `set` and not `tsv::set`. Tcl runs `tsv::set` there. Code outside the namespace `tsv` gets the same command as in Tcl. Without this rule, the commands of `tsv` stop the inline forms in the namespace `tsv`.

## Platforms

The commands use `std.Thread`, so they build for Linux, macOS, and Windows. The channel commands of `thread::transfer`, `thread::detach`, and `thread::attach` need the channel capability, which exists on Linux, macOS, and Windows. The default WebAssembly build (`ztcl.wasm`) has no threads. `zig build wasm-threads` makes two WebAssembly builds with threads. See "WebAssembly" below. ThreadSanitizer runs on Linux: `tools/tsan/tsan.tcl`.

## WebAssembly

Each thread is a Web Worker, or a `worker_threads` worker in Node.js, with its own instance of the module. `web/ztcl-threads.mjs` is the host. [WebAssembly](webassembly.md#threads) has the API.

- On a cross-origin isolated page and in Node.js, the host uses `ztcl-threads.wasm`. All instances use one shared memory, so the group, the queues, `tsv`, the mutexes, the conditions, the stop flags, and the totals are in a `SharedArrayBuffer`. The code of the native platforms runs there. `src/webthread.zig` gives it the parts of `std.Thread` and `std.Io`: a thread start through the host, a futex on `memory.atomic.wait32`, a lock, and an allocator with a lock. The main interpreter also runs in a worker, because a browser does not allow `Atomics.wait` on its main thread. The output of the threads goes to the main worker, which sends it to the host every 50 ms.
- Without cross-origin isolation, the host uses `ztcl-async.wasm` (`src/webasync.zig`). Each instance has its own memory. A message is a script, and the reply is the result in a byte form that keeps the kind of each value. Only the commands that do not wait work. Each command that waits gives an error that names the missing isolation. Only the limits of one thread apply, and a stop is `Worker.terminate()`.
- GitHub Pages cannot set the headers COOP and COEP. A service worker can add them on a static site. [Embedding](embedding.md#threads-on-the-web) has the steps.

## Differences from the Thread package

- No value is shared by pointer, and `tsv` values keep their list and number forms.
- Each thread has limits, and a group has totals.
- The `ttrace` package, `tsv::array bind`, and the `-eventmark` wait of `thread::broadcast` are absent.
