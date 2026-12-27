# Limits and capabilities

ztcl runs scripts that you did not write. A script gets no host access by default, and two exact limits bound its CPU work and its memory. Tcl has `interp limit` for commands and time, and no memory limit. ztcl has `interp limit` too, for one child.

## The compute limit

The compute limit bounds the CPU work of a script. It counts compute units. At the limit, the script stops with the error `compute limit reached`. `catch` and `try` cannot catch it.

One compute unit is about one Tcl command executed:

- Each command call is one unit. A command that the compiler puts inline keeps one unit for the command that it replaces.
- Each pass of a loop is one unit, and each guard is one unit. Each run of the script of `time` and `timerate` is a pass.
- Each run of a `fileevent` handler is one unit, plus the units of its commands.
- Work on large data costs units in proportion to its size: one unit for each 4,096 bytes of data. A list element, a table entry, and a compare of a sort count as 64 bytes each.

A compute unit is not one bytecode. The interpreter, the JIT, WebAssembly level 3, and the superinstructions give the same count, so a limit gives the same result for each way that the code runs. The count uses no clock, so a slow machine stops a script at the same point as a fast one. The JIT gives the same counts as the interpreter on the whole Tcl test suite.

The nearest feature of Tcl is `interp limit PATH commands`. The compute limit also charges for the size of the data. In ztcl, `interp limit PATH commands` counts the same compute units for one child, and a parent can raise it from its `-command` script.

- `ztcl`: `--compute N`. `--report` writes the compute units used to stderr.
- Zig: `Interp.compute_limit`, the units that are left.
- JS: the option `computeLimit`.

For example, `--report` shows the compute units of this script:

<!-- console: mem= peak= -->
```console
$ cat sum.tcl
set s 0
foreach x {1 2 3 4 5 6 7 8 9 10} {incr s $x}
puts $s
$ ztcl --report sum.tcl
report compute=26 mem=224344 peak=225824
gc collections=0
55
$ ztcl --compute 20 sum.tcl
sum.tcl:2: compute limit reached
...
```

A sort of a list of 100,000 elements uses about 26,600 units, most of them for the data.

Try it here. The loop below has no end, and the compute limit stops it. The gauge shows the compute units as they count. Change the limit and the loop runs again. The gauge runs in the same interpreter as the loop, so its count includes the work of the gauge.

<!-- live -->
```tcl
# A loop with no end: the compute limit stops it.
set laps 0
while 1 {
    incr laps
}
```

## The memory limit

The heap of an interpreter and its children never goes above twice the memory limit. One command can go over the limit by at most the limit itself. A large request stops before the allocation.

- At the limit, the script stops with the error `the script used too much memory`.
- The collector can move the point of the error between two runs. `--gc off` (Zig: `gc_on = false`) makes it exact.
- `ztcl`: `--mem BYTES` (default 2 GiB). `--mem 64M` is 64 MiB: K, M, and G are units of 1,024, in each flag of a size. Zig: `Interp.mem_limit`. JS: `memLimit`.
- `interp limit PATH memory` counts the pages of the heap that a child took. A child shares the heap and the collector of its parent by default, so its count can change with the garbage of the parent. An embedder gives each new child a heap of its own with `ztcl_set_child_heap(h, 1)` (Zig: `Interp.child_own_heap`): the count of such a child depends only on its own scripts, and values pass between the heaps as copies. `interp share` and `interp transfer` pass a channel between two heaps, and the handler of `chan create` or `chan push` runs in the interpreter that made it.
- `interp limit PATH channels` is the most open descriptors of a child and its own children together. A safe child starts with 64, so an untrusted script cannot take each descriptor of the process. `interp limit PATH channels -value N` sets another number, and an empty value removes the limit. Another child, and the interpreter of the embedder, have no limit.
- The process can hold up to 16 MiB more than the count of the heap. These are free pages of the heap that the interpreter keeps for its next pages, so a collection does not give them to the system and map them again. The count and the limit do not include them. Zig: `Interp.counter.spare.max` (0 gives each free page back at once).

Nesting limits also protect the native stack: the recursion limit of Tcl, 1000 levels by default (`interp recursionlimit`), 2000 levels of nested scripts, and a limit of the native stack itself. In the web module the limit of the native stack comes first, as a browser has a small stack: a plain proc runs about 440 levels deep. With the runtime of `ztcl compile --wasm` a compiled proc runs about 620 levels deep, and one that the interpreter runs about 220. In a worker of a browser, and in each thread of the web build, all of these are about half.

## Capabilities

The default interpreter has no command that reaches the host. `puts` writes to a callback of your program. Turn on a capability with `--allow NAME,NAME` in the `ztcl` program, or with `Interp.allow` in Zig. The `ztcl` program and a program of `ztcl build` have `clock` and `event` by default, and `ztcl --deny clock,event` turns them off.

| Capability | Commands | Policy of the host |
|---|---|---|
| `package` | `package require` of Tcl packages | |
| `interp` | `interp create` and child interpreters | A child never has more capabilities than its parent. |
| `clock` | `clock`, `time`, `timerate` | The time and the zone data come from a callback. |
| `channels`, `file` | `open`, `read`, `gets`, `file`, `glob`, and the other channel commands | The real paths of the host, as in tclsh, with symlinks followed. With `--root DIR`, one root folder that `..` and symlinks cannot leave. On Windows the root is the drive of the real root folder (`C:/`), with the path rules of Windows: as Win32, a name loses the dots and spaces at its end (`a. ` is `a`), and a path with `//?/` keeps them and gets an error. `--root-paths posix` gives it the paths of POSIX. With `--read-only A,B`, only the host folders A and B, for reading only, and with `--write C`, also the host folder C for reading and writing (see below). An embedder gets the root folder unless it turns on host mode. |
| `embedded` | `open` for reading, `source`, `glob`, the queries of `file`, and `zipfs`, on the zip mounts under `//zipfs:/` only | A path outside a mount is the error "permission denied". See [Build a program](build.md). |
| `event` | `after`, `vwait`, `update`, `fileevent` | The clock comes from a callback. |
| `socket` | `socket`, [`ztcl::socket`](modules/socket.md) | A network policy (`--net`): `loopback` (the default), an allowlist of hosts, ranges, and ports, or `any`. It holds for each UDP datagram too, and a multicast group needs a policy that allows it. |
| `thread` | `thread::*`, `tsv::*`, `tpool::*` | Limits for each thread and totals for the group. See [Threads](threads.md). |
| `exec` | `exec`, `pid`, and pipelines, and each command of `env` | A program list (`--exec-allow`) and a time limit (`--exec-timeout MS`, or the key `exec_timeout` in a project). `exec` includes `env`: each program gets the environment of the user, or only the variables of `--exec-env` when it is given, or of the key `exec_env` in a project. A program reads the environment already, so this adds no power. |
| `launch` | `ztcl::open` | A URL (`http`, `https`, or `mailto`) or a file in the default app of the host. A file also needs `file`. A file of a type that the system runs as code is an error: `.exe`, `.bat`, `.lnk`, and others on Windows, and an app bundle, `.command`, `.pkg`, a file with an execute bit, and others on macOS, and a `.desktop` file, a file with an execute bit, and others on Linux. The app is outside the root folder and each limit. Windows, macOS, and Linux have a backend in this version. |
| `registry` | `ztcl::win::registry` | The keys of a list (`--registry-allow KEY,KEY`) and the keys below them, on Windows. An empty list reaches no key. A key such as `Run` starts a program at the next login, so list only the keys of your app. |
| `credential` | `ztcl::win::credential` | The generic credentials of the Credential Manager of the services of a list (`--credential-allow S,S`), on Windows. An empty list reaches no service. |
| `dde` | `dde` (package `dde` 1.5.0, or 1.4.4 of Tcl 8.6) | DDE on Windows. A client reaches the services of a list (`--dde-allow S,S`, or `*`). A server of `dde servername` lets other desktop programs of the user run scripts in the interp, unless a `-handler` proc decides what runs (`--dde-strict` makes the proc a need). The `tclsh` names turn it on, with `*`. |
| `keychain` | `ztcl::mac::keychain` | The generic passwords of the login keychain of macOS, for the services of a list (`--keychain-allow S,S`) only. An empty list reaches none. A secret goes to the script as a string. |
| `defaults` | `ztcl::mac::defaults` | The string values of the user defaults of macOS, for the domains of a list (`--defaults-allow D,D`) only. An empty list reaches none. |
| `screen` | `ztcl::screen` | Pictures of the screen of the user, of one display, and of one window, as PNG files ([`ztcl::screen`](modules/screen.md)). The consent of the system is the second gate: the dialog of the portal, the Screen Recording permission of macOS, or the picker of the browser. A picture with no `-file` goes to a new file of the temp folder of the host. |
| `linux` | `ztcl::linux::dbus`, `ztcl::linux::settings`, `ztcl::linux::screenshot` | Calls of the services of the D-Bus session bus of the user and of the system bus, on Linux, and the Settings and Screenshot portals. A call reaches each service of the bus, such as the desktop portals and the secret service. A call waits at most its time limit, 5,000 ms by default. |
| `notify` | `ztcl::notify` | A notification of the system with a title, a subtitle, and a body: at most 256 bytes for the title and the subtitle and 4,096 for the body, in UTF-8. macOS shows it with `osascript`, and the texts are arguments of the script. Windows shows a toast of the notification center. Linux calls the notification service of freedesktop on the D-Bus session bus. |
| `service` | `ztcl::service` | Messages to the service manager of the process, such as `READY=1` for systemd ([`ztcl::service`](modules/service.md)). They go to the socket of `NOTIFY_SOCKET` in the environment of the host and to no other, in at most 4,096 bytes. The script gives no path and sees none. |
| `device` | `ztcl::device` | Vibration, haptics, battery, and network state of a phone, from `hosts.device` of the embedder. No host gives the error `ZTCL DEVICE UNAVAILABLE`. |
| `location` | `ztcl::location` | The position of a phone, from `hosts.device` of the embedder, after the user's permission of the OS. No host gives the error `ZTCL LOCATION UNAVAILABLE`. |
| `sensors` | `ztcl::motion` | The motion sensors and the heading of a phone, from `hosts.device` of the embedder. No host gives the error `ZTCL MOTION UNAVAILABLE`. |
| `audio` | `ztcl::audio` | Sounds and the audio session of a phone, from `hosts.device` of the embedder: at most 64 MiB for one sound and 1,000 plays of `-loop`. A sound file needs `channels`, and the host gets only its bytes. No host gives the error `ZTCL AUDIO UNAVAILABLE`. The audio engine: the PCM of each sound counts in the memory limit, a sound is at most 20 minutes, one `render` at most 10 minutes, and `render` spends one compute unit for each block of 64 frames of each voice. |
| `vm` | `ztcl::vm` | A small Linux guest on the hypervisor of the host: Virtualization.framework on macOS, KVM on x86-64 Linux, and the Windows Hypervisor Platform on x86-64 Windows. The limits of `Interp.hosts.vm`: 4 CPUs, 2,048 MB, and 4 guests by default. Its paths also need `file` and stay below the root folder. A share or a disk is read-only unless it says `rw`. A child interp never has it. See [`ztcl::vm`](modules/vm.md). |
| `random` | The WASI import `random_get` of `ztcl::wasm`, and `ztcl::crypto random` | Entropy of the system. `rand()` takes its first seed from the host with no capability. `ztcl --seed N` fixes that seed, for tests. |
| `env` | The array `env`, `info hostname`, and `ztcl::win::folder` on Windows | A copy of the environment of the user in the array `env`, as in tclsh. With `exec`, a program gets the array as it is at the time of the `exec`; with `env` alone, a write to the array reaches no program. The name of the host and the folders of the user. It starts no program. A child interp has it when its parent has it, and shares the array with its parent, as in Tcl. |
| `sqlite` | No command | The name is kept for SQLite and its module `ztcl::sqlite` ([#1218](https://github.com/beetlebugorg/ztcl/issues/1218)). No release has SQLite yet, so this capability turns on no command. |
| `cext` | `load` of Tcl C packages, in a build with `-Dcext` | The code of a package runs with the rights of the process, outside the root folder and each limit. It is not sandboxed. |
| `meter` | `ztcl::meter`, and `-meter` of `thread::create` and `interp create` | The counts of compute units, time, memory, and I/O of [Metering](metering.md). The counts of time depend on the host, so a script with this capability is not deterministic. |
| `vm_downgrade` | `-allow-downgrade` of `ztcl::vm image install` and `image fetch` | A release of an image with a counter below the highest that the store has seen. Each program that uses the store then boots the older image. |

### Read-only folders

A monitor reads `/proc` and `/sys` and writes nothing, but `file` in host mode also lets a script write each file of the user. `--read-only` gives `file` and the channels a list of host folders, for reading only:

```sh
ztcl --allow file,channels --read-only /proc,/sys monitor.tcl
```

- A path keeps its host form, such as `/proc/self/stat`, and a script reads it as in tclsh: `open`, `read`, `glob`, `file exists`, `file stat`, and `cd`.
- An open for a write, a delete, a rename, a copy, a new folder or link, and a change of the attributes or the time give `POSIX EACCES {permission denied}`.
- A path outside each folder is the same error, and `file exists` of it gives 0. The root of the host cannot be a folder of the list.
- A symlink inside a folder works, such as `/proc/self` or the links of `/sys/class`. A symlink out of the folder, `..` above it, and a link of `/proc` to another folder, such as `/proc/self/root` or `/proc/self/cwd`, are refused. On Linux the kernel checks each open (`openat2` with `RESOLVE_BENEATH` and `RESOLVE_NO_MAGICLINKS`), also when another process changes the tree. macOS follows no symlink in a folder of the list.
- A child interp and a thread get the same folders. An isolated thread (`-isolate process`) gets none. `file readlink` gives an error.
- Linux and macOS only. An embedder calls `fsroot.setReadOnly` with the list, in place of `setRoot` or `setHost`.

`--write A,B` adds host folders for reading and writing to the same list. A check script can then read a tree and write only its output folder:

```sh
ztcl --allow file,channels --read-only "$PWD" --write "$PWD/.gate" --tclsh .gate/check.tcl
```

- A path below a writable folder has the rules of `--root`: `open` for a write, `file delete`, `file rename`, `file mkdir`, and `file copy` work. No symlink is followed, and `..` cannot leave the folder. On Linux the kernel checks each open (`openat2` with `RESOLVE_BENEATH` and `RESOLVE_NO_SYMLINKS`).
- The longest folder of a path counts, so a writable folder can be inside a read-only folder. A read-only folder inside a writable folder, or one folder in both lists, is an error. The writable folder itself cannot be deleted or renamed.
- The current folder starts as the current folder of the process when a folder of the list holds it, else `/`. A script then gives a path from there, as in tclsh.
- An embedder calls `fsroot.setFolders` with the two lists.

`--read-only` and `--write` add to one list. That list and `--root` replace each other: the last one on the command line counts.

### A script names its capabilities

A script of one file can name the capabilities that it needs, and a root folder, in comment lines before its first command:

```tcl
#!/usr/bin/env ztcl
#: allow thread meter event
#: root .
```

The lines are comments, so tclsh runs the script with no change. They are a request: the `ztcl` program reads them before any code of the script runs, and gives each capability that `--allow` has not given only after a yes of the user. `#: root` is a folder relative to the folder of the script, and a `--root` of the command line comes first.

- On a terminal, `ztcl` names the script, each capability with a line of what it reaches, and the root folder, and reads the answer: `y` for this time, `a` for always, or `n`. The keys typed before the question are dropped. `exec`, `launch`, and `cext`, and `file` and `channels` with no root folder, get a warning: they give the script the full power of the user. A root folder above or beside the folder of the script gets a warning too, and the top of a disk or the home folder counts as no root.
- "Always" stores the capabilities that the question showed, with the files of the run (the root folder, or the files of the user), under the SHA-256 of the real path and the text of the script, in `.ztcl_allow` in the home folder of the user (mode 0600, or on Windows a DACL of the user only). A changed file, the same text at another path, another root, or a capability that the question did not show gets the question again. The answer of `ztcl run` is one line for the folder of a project, with the hash of its code (see [projects](projects.md)). A store that is no regular file of the user, or that others can write, counts as no store. On Windows, others can write when the DACL gives a write right to another account than the user, SYSTEM, and the Administrators.
- With no terminal, the `ztcl` program stops with the flags that give the capabilities, for example `--allow thread,meter,event --root /path/of/the/script`. It never answers yes for the user.
- A line of `#:` after the first command, an unknown capability, a second `#: root`, or a control character in `#: root` is an error with its line. The path of the script and the root folder go to the terminal with no control code.
- A script with `file` and no root folder can change `.ztcl_allow` like each other file of the user: that is one more reason that `file` with no root is the full power of the user.
- An embedder, the WebAssembly build, `--tclsh`, and a program with the name of tclsh do not read the lines.

> [!WARNING]
> `exec` is not sandboxed. A process from `exec` runs outside the root folder and outside each limit, with the full power of the user. Turn it on only for scripts that you trust.

Built-in modules such as [`ztcl::json`](modules/json.md) need no capability.

## Determinism

With no capability on, the output of a script depends only on the script, its inputs, and the noise seed. `rand()` has a random seed (`ztcl --seed N` fixes it, for tests), and `info commands` and `array names` have a fixed order. With threads or the event loop on, the order of events depends on the system.

## Example

```sh
ztcl --compute 1000000 --mem 64M --allow channels,file --root ./data script.tcl
```

In Zig:

```zig
it.compute_limit = 1_000_000;
it.mem_limit = 64 << 20;
const cap = ztcl.interp.Capability;
try it.allow(@intFromEnum(cap.channels) | @intFromEnum(cap.file));
```

[Embed in Zig](embedding.md#capabilities) has the data that each capability needs, and [Security](../SECURITY.md) has the security model, the isolation levels, and the known limits.
