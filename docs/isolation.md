# Isolated threads

A thread of ztcl runs at an isolation level. The level sets what a crash, a bad C package, or a hostile script in the thread can reach. `thread::create -isolation LEVEL` picks the level, and the default is `interp`.

```tcl
set t [thread::create -isolation process {proc sq x {expr {$x * $x}}; thread::wait}]
thread::send $t {sq 12}
```

The script of the thread is the same at each level. `thread::send`, `tsv`, the mutexes, the conditions, the errors, and `thread::join` work the same way. [Threads](threads.md) has the commands.

## The levels

- `interp`, the default: the thread has an interpreter of its own in the same process. It shares no interpreter data, but a crash or a bad C package ends the whole process. Each target with threads has it.
- `process`: the thread runs in a child process, in the sandbox of the system. A crash, a memory error, or a bad C package ends only the child. Linux, macOS, and Windows have it.
- `vm`: the thread runs in a guest of `ztcl::vm` with its own Linux kernel, on Linux with KVM in this version. The guest has one program, the `ztcl` program (`tools/vm-guest/pack-iso.tcl` makes its initramfs), and no files, sockets, or programs of the host: the thread gets the capabilities of its creator less `file`, `channels`, `socket`, `exec`, `env`, `sqlite`, `launch`, `registry`, `keychain`, `defaults`, `notify`, and `vm`. The creator needs the capability `vm`, and the embedder gives the kernel and the initramfs of the guest (`Host.iso_kernel` and `iso_initrd`; the `ztcl` program reads `ZTCL_VM_ISO_KERNEL` and `ZTCL_VM_ISO_INITRD`). The first `vm` thread boots the guest and takes a snapshot of it; each later one is a clone of that snapshot (see [`ztcl::vm`](modules/vm.md#snapshots)).
- `wasm` (another instance of the wasm engine) and `vm-confidential` are planned. They give `ZTCL ISOLATION LEVEL` in this version.

Use `process` for code that you did not read, such as the code of an agent or a C package from another project, and for work that can crash. Each message to a `process` thread costs a round trip between two processes, so keep the messages large and few.

## The sandbox of each system

The child gets the capabilities, the compute limit, and the memory limit of the thread. The system adds the limits of this table.

| | Linux | macOS | Windows |
|---|---|---|---|
| The sandbox | User, PID, mount, IPC, UTS, cgroup, and network namespaces, Landlock, and a seccomp filter | `sandbox_init` | An AppContainer and a Job Object |
| Files | The root folder of the creator, in a new root with a new `/proc` | The root folder of the creator | The root folder of the creator |
| Network | Only with `socket`. Without it, the child is in a new network namespace. | Only with `socket` | Only with `socket` |
| Programs | No program can start, unless the thread has `exec` | No program can start, and no Mach service, unless the thread has `exec` | One process in the job, so `exec` fails, unless the thread has `exec` |
| Memory | `memory.max` at the memory limit plus 64 MiB | The parent ends a child past its memory limit plus 128 MiB | The job ends a child past its memory limit plus 64 MiB |
| Other | `pids.max` 32, `cpu.max` one CPU | | |

The margin over the memory limit is for the `ztcl` program of the child. A child that does not stop within 2 seconds at the end of the group gets a kill.

On Linux the level needs unprivileged user namespaces, mounts in them, a delegated cgroup v2 with the `cpu`, `memory`, and `pids` controllers, and Landlock. A system with no such feature gives `ZTCL ISOLATION LEVEL` with the name of the feature. Ubuntu limits user namespaces with AppArmor by default.

## Files of the host

A creator in host mode, such as the `ztcl` program with no `--root`, has the files of the user. A `process` thread of that creator gets `ZTCL ISOLATION HOSTFILES` when the creator has `file` or the channels: "give the thread a root folder, or pass -files host". Choose one:

- Run the creator with a root folder (`ztcl --root DIR`). The child gets that folder.
- Pass `-files host`. The child gets the files of the user, and keeps the other limits: the process, the memory limit, and the network and program limits.

`-files host` is an error from a creator with a root folder, and with no `-isolation process`.

> [!WARNING]
> On Windows, `-files host` runs the child with no AppContainer, because an AppContainer reaches no folder of the user. The child keeps the Job Object and gets a token with no privilege, with the administrators group for deny only. It has no network limit of the system: with `socket`, the child reaches each address that the user can reach. Without `socket`, the interpreter has no socket command.

## Programs in an isolated thread

A `process` thread with the capability `exec` in its `-caps` can start programs, such as a shell, a build, or Claude Code (`ztcl code claude`, see [`ztcl::code`](modules/code.md#claude-code-in-a-harness)). A program needs the files of the system, so the thread needs `-files host`. A `process` thread with `exec` and no `-files host` gets `ZTCL ISOLATION HOSTFILES`.

```tcl
set t [thread::create -isolation process -files host -caps {exec channels file} \
    -write [list [pwd] /tmp]]
thread::send $t {exec sh -c {echo ok > /tmp/a.txt}}   ;# works
thread::send $t {exec sh -c {echo no > ~/b.txt}}      ;# Permission denied
```

`-write PATHS` lists the only paths that the thread and its programs can change. Each other file stays readable, and each file can run. Each path is absolute, and a path can be a file. The thread also gets `/dev/null`, `/dev/tty`, and the terminals of `ztcl::pty`. With no `-write`, the thread and its programs change each file that the user can change.

| | Linux | macOS | Windows |
|---|---|---|---|
| The sandbox of the programs | The namespaces and the cgroup of the thread. The seccomp filter is off, as programs need system calls that it refuses. | A profile that allows by default, as programs need Mach services such as the keychain | The Job Object of the thread, with no limit of one process |
| `-write` | Landlock: read and execute each file, each right below the paths | The profile denies each write outside the paths | Not available yet: `-write is not available on Windows yet` |
| Network | Only with `socket`. Without it, the thread has its own network namespace with a loopback interface and no route out, so a program can test a server on 127.0.0.1 or ::1 | IP only with `socket` | Each address of the user |
| Limits | `pids.max` 4,096 and no `cpu.max` | | |

Each program of the thread stays in the sandbox, as does each program that it starts. A program in the thread has the network, the processes, and the files that the sandbox gives it, and the limits of the interpreter do not apply to it. On Linux the thread has its own PID namespace, so `ps` in it lists only the processes of the thread.

> [!WARNING]
> A program can still ask a service outside the sandbox to do work for it, and the service does the work with the full power of the user. `-write` does not stop this. Examples:
>
> - On Linux with Landlock ABI 9 or later, a thread with no `socket` cannot connect to a UNIX socket with a path outside its root folder and its `-write` paths. With `socket`, or on an older kernel, a program can connect to the session bus in `$XDG_RUNTIME_DIR`, to `/var/run/docker.sock`, to systemd-resolved (a DNS lookup with the network off), or to an ssh or a gpg agent, and these can start processes outside the sandbox.
> - On macOS, the profile allows Mach services by default, so `launchctl` and `open` start programs outside the sandbox.
>
> Use `-isolation vm` when a program must not reach the services of the host.

## Sends back to the parent

A thread can send a script to the main thread, as in the Thread package. That script runs in the parent with all of the power of the parent. The sandbox limits the child, and a send to the parent goes past it.

A thread of `thread::create -caps LIST` with no `thread` in LIST has no `thread::send`, so it cannot send a script to the parent. Use it for code that must not reach the parent.

When you review the code of a parent:

- Find each script that a child can send, and each proc that such a script calls.
- A send from a child is input. Check it as a line from the network: no `eval`, `uplevel`, or `subst` of its text.
- A result of `thread::send` is data from the child. Parse it, and do not run it.

## Move a channel to a thread

`thread::transfer` moves an open channel into a `process` thread, back to the parent, and from one isolated thread to another through the parent. The system handle and the buffered input move, and the channel keeps its name. Use it to give a sandboxed thread one file or one connection, and no `file` or `socket` capability.

```tcl
set t [thread::create -isolation process {thread::wait}]
set f [open report.txt]
thread::transfer $t $f
thread::send $t [list gets $f]
```

| Channel | Linux | macOS | Windows |
|---|---|---|---|
| A file or a pipe | Moves | Moves | Moves |
| A console | Stays | Stays | Moves |
| A socket | Moves | Moves | Moves |
| A server socket, a command pipeline, a channel in memory, a terminal | Stays | Stays | Stays |

Linux and macOS send the descriptor with `SCM_RIGHTS`. Windows uses `DuplicateHandle`, and the parent pulls a handle out of a child, because a child in an AppContainer cannot open its parent. A socket to a child on Windows moves with `WSADuplicateSocketW`.

A channel that stays gives an error, and the channel stays open in the sender. A channel whose `thread::attach` fails in the other process stays detached there, and closes at the end of the group. [Threads](threads.md) has the commands.

## Limits of this version

- A `process` thread cannot create a thread: `thread::create` in the child gives `too many threads at the level interp: the limit is 0 (flag --threads)` with the code `THREAD LIMIT interp`.
- The `ztcl` program starts the child (`Interp.iso_runner`). An embedder that is not the `ztcl` program sets `iso_runner` to the path of a `ztcl` program, or gets `ZTCL ISOLATION RUNNER`.
- `tsv`, the mutexes, the conditions, and `thread::eval` in the child go through the parent, so each one costs a round trip.

## Errors

| `errorCode` | When |
|---|---|
| `ZTCL ISOLATION LEVEL` | The level does not exist on this system, or the system has no feature that the level needs. |
| `ZTCL ISOLATION HOSTFILES` | A creator in host mode with files asks for a `process` thread with no `-files host`, or `-files host` comes with a root folder or with no `-isolation process`. |
| `ZTCL ISOLATION EXEC` | A `process` thread asks for `exec`, and its creator has a program list, a time limit, or a fixed environment for `exec`, which the thread would not have. |
| `ZTCL ISOLATION RUNNER` | The embedder gave no `ztcl` program for the child. |
| `ZTCL ISOLATION START` | The child did not start. |
| `ZTCL ISOLATION TRANSFER` | The channel cannot move to or from a `process` thread on this system. See the table of "Move a channel to a thread". |
| `ZTCL ISOLATION BROKER` | The parent does not run a command for the child, or the parent of the thread is gone. |

The protocol between the parent and the child is in the design notes of the repository (`docs/dev/isolation.md`).
