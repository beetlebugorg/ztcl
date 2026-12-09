# Module `ztcl::pty`

`ztcl::pty` runs a program on a pseudo-terminal (PTY): the program sees a terminal on its input and output, and the script reads and writes the other side as a channel. A terminal widget uses it to run a shell or a full-screen program.

```tcl
set t [ztcl::pty spawn -size {80 24} /bin/sh]
puts -nonewline $t "echo hello\r"
flush $t
after 200
puts [read $t]            ;# the echo and the output, with the escape sequences of the terminal
ztcl::pty resize $t 100 30
ztcl::pty status $t       ;# running
close $t
```

## Capability

`ztcl::pty` exists only with the capability `exec` (`--allow exec`), and the reads and writes of its channel need `channels`, as for `open "|cmd"`. The program goes through the same checks as a program of [`exec`](../processes.md): the `PATH` of `exec_host.env`, the allowlist `exec_host.allow`, and `exec_host.allow_root`. `exec_host.timeout_ms` ends a program that runs too long.

The program runs outside the root folder and outside each limit of the interpreter, with the full power of the user. It is not sandboxed.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::pty)

| Command | Description |
|---|---|
| [`ztcl::pty spawn ?-isolation none\|vm? ?-size {COLS ROWS}? ?-cwd DIR? ?-env {NAME VALUE ...}? ?VM OPTION ...? ?--? PROGRAM ?ARG ...?`](https://beetlebug.org/ztcl/reference/ztcl-pty/spawn/) | Starts a program on a new pseudo terminal and gives a channel. |
| [`ztcl::pty resize CHANNEL COLS ROWS`](https://beetlebug.org/ztcl/reference/ztcl-pty/resize/) | Sets the size of the terminal. |
| [`ztcl::pty size CHANNEL`](https://beetlebug.org/ztcl/reference/ztcl-pty/size/) | Gives the size of the terminal. |
| [`ztcl::pty status CHANNEL`](https://beetlebug.org/ztcl/reference/ztcl-pty/status/) | Gives whether the program runs, or how it ended. |
| [`ztcl::pty pid CHANNEL`](https://beetlebug.org/ztcl/reference/ztcl-pty/pid/) | Gives the process id of the program. |
| [`ztcl::pty tty raw\|restore\|size`](https://beetlebug.org/ztcl/reference/ztcl-pty/tty/) | Sets raw mode on the terminal of the program of the interpreter, or gives its size. |
| [`ztcl::pty kill CHANNEL ?SIGNAL?`](https://beetlebug.org/ztcl/reference/ztcl-pty/kill/) | Sends a signal to the program. |

[//]: # (end commands)

### spawn

```tcl
ztcl::pty spawn ?-isolation none|vm? ?-size {COLS ROWS}? ?-cwd DIR? ?-env {NAME VALUE ...}? ?VM OPTION ...? ?--? PROGRAM ?ARG ...?
```

Starts `PROGRAM` with its arguments on a new PTY and gives a channel. The channel is readable and writable, binary, and has no buffering. `fileevent` and `fconfigure -blocking 0` work on it as on a pipe.

| Option | Default | Description |
|---|---|---|
| `-size {COLS ROWS}` | `{80 24}` | The size of the terminal. |
| `-cwd DIR` | the current folder of `file` | The working folder: a folder of `file`, so it needs the capability `file`. |
| `-env {NAME VALUE ...}` | none | Pairs added to the environment of `exec_host.env`. |
| `-isolation none\|vm` | `none` | `vm` runs the program in a new guest of `ztcl::vm`: see [A program in a guest](#a-program-in-a-guest). |

The program runs directly from its argument list, with no shell. Its environment is `exec_host.env`, then the pairs of `-env`, then `TERM=xterm-256color` when no entry sets `TERM`.

### resize and size

```tcl
ztcl::pty resize CHANNEL COLS ROWS
ztcl::pty size CHANNEL
```

`resize` sets the size of the terminal, and the program gets the change (SIGWINCH on Linux and macOS, the console event on Windows). `size` gives `{COLS ROWS}`.

### status

```tcl
ztcl::pty status CHANNEL
```

Gives `running`, `{exit CODE}`, or `{signal NAME}` (for example `{signal KILL}`), with no wait. The status stays until `close`.

### kill

```tcl
ztcl::pty kill CHANNEL ?SIGNAL?
```

Sends a signal to the program. `SIGNAL` is `HUP` (the default), `INT`, `QUIT`, `KILL`, `TERM`, `CONT`, `STOP`, `WINCH`, the same names with `SIG` in front, or a number from 1 to 64. The [platforms](#platforms) differ in what a signal does.

### pid

```tcl
ztcl::pty pid CHANNEL
```

Gives the process id of the program. In a `process` thread on Linux, the id is the id in the PID namespace of the thread, as the program sees it.

### tty

```tcl
ztcl::pty tty raw|restore|size
```

Acts on the terminal of the program that runs the interpreter, such as the `ztcl` program, for a full-screen program in Tcl. `raw` turns off the echo, the line input, and the keys of signals, so each key comes as its bytes. `restore` puts back the mode from before the first `raw`. `size` gives `{COLS ROWS}`. On Windows, `raw` also turns on the virtual terminal input and output of the console. `ztcl code claude` uses it.

### close

`close $t` closes the PTY and ends the program: the program gets the hangup of its terminal, and after 500 ms each process of its tree that still runs ends. `close` does not report the exit code as an error, because a terminal program often ends with a code other than 0.

## A program in a guest

`-isolation vm` runs the program on a PTY of a new guest of [`ztcl::vm`](vm.md), as `exec -isolation vm` runs a pipeline. It needs the capability `vm`, and it works on x86-64 Linux with KVM and on x86-64 Windows with the Windows Hypervisor Platform. On Windows the guest has one CPU. The options `-image`, `-snapshot`, `-memory`, `-cpus`, `-net`, `-allow`, `-deny`, `-dns`, `-share`, `-kernel`, `-initrd`, and `-cmdline` go to `ztcl::vm create`, and the default is `-image ztcl-guest`. Each `-share {HOST GUEST ?rw?}` goes at its folder `GUEST` of the guest before the program starts.

```tcl
set t [ztcl::pty spawn -isolation vm -memory 256 -size {100 30} /bin/busybox sh]
ztcl::pty resize $t 120 40    ;# the shell of the guest gets SIGWINCH
close $t                      ;# ends the program and deletes the guest
```

In a guest:

- The agent of the guest makes the PTY (`docs/dev/vm-agent.md`), with the same raw mode, window size, and SIGWINCH as a PTY of the host. The image needs an agent with the feature `pty`; an older agent gives `ZTCL VM AGENT`.
- `PROGRAM` is a program of the guest: a bare name goes through the `PATH` of `-env`, or `/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin`. The allowlist of `exec` does not apply.
- The environment is the pairs of `-env`, then `TERM=xterm-256color` when no pair sets `TERM`. No variable of the host goes to the guest.
- `-cwd` is a folder of the guest, and it needs no capability `file`.
- The channel is one end of a socket pair. A thread of the host copies its bytes to the guest and back.
- `resize`, `size`, `status`, and `kill` work as on the host. `size` gives the last size of `spawn` or `resize`. `kill` sends the signal to the process group of the program.
- `close` sends SIGHUP. After 500 ms the program gets SIGKILL, and the guest goes away. `exec_host.timeout_ms` ends the program as on the host.

The program runs as root of the guest. It reaches only the shares, the network of `-net nat` under `-allow` and `-deny`, and the guest itself. [Claude Code in a guest](../dev/vm-claude.md) has the setup of a program of the host, such as Claude Code, from a read-only share of `/usr`.

## Platforms

| | Linux | macOS (arm64 and x86-64) | Windows (x86-64) |
|---|---|---|---|
| The terminal | `/dev/ptmx` with `TIOCGPTPEER` (or `TIOCGPTN` and `/dev/pts/N` on a kernel before 4.13) | `posix_openpt`, `grantpt`, `unlockpt`, and `ptsname_r` | ConPTY: `CreatePseudoConsole` on two pipes |
| The start | `fork`, `setsid`, `TIOCSCTTY`, and `execve` | `posix_spawn` with `POSIX_SPAWN_SETSID` and `POSIX_SPAWN_CLOEXEC_DEFAULT`, so the program gets descriptors 0, 1, and 2 only: the first open of the terminal goes on 0 and makes it the controlling terminal, with copies on 1 and 2, and `-cwd` uses `posix_spawn_file_actions_addfchdir_np` | `CreateProcessW` with `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE` and no handle of the parent |
| The process tree | the cgroup of `exec`, which the child joins before `execve`, so a descendant after `setsid` or a double fork stays in it; or the process group | the process group of `exec` | the Job Object of `exec` |
| `-size` and `resize` | 1 to 10,000 for each side | 1 to 10,000 for each side | 1 to 32,767 for each side |
| `size` | the size of the terminal from the kernel | the size of the terminal from the kernel, as on Linux | the last size of `spawn` or `resize` |
| `kill` | the signal to the process group | the signal to the process group | `INT` writes Ctrl-C (byte 3) to the input; `CONT`, `STOP`, and `WINCH` have no effect; each other signal ends the Job Object; a number is from 1 to 64, where 2 is `INT`, and 18, 19, and 28 (`CONT`, `STOP`, and `WINCH` on Linux) have no effect |
| `close` | the kernel sends SIGHUP to the session | the kernel sends SIGHUP to the session | `ClosePseudoConsole` sends the close event to the program |
| The output | the bytes of the program | the bytes of the program | the console renders the program and sends VT escape sequences |

On Windows a program writes to a console, and ConPTY turns that console into the escape sequences of a VT terminal, so the output of a program has cursor moves and colors even when the program writes plain text. The end of the program gives the end of the file on the channel. Linux reports EIO on the master side, and the channel reads it as the end. On Windows the channel closes the pseudo console when the last process of the program ended, and then reads the rest of the output and the end.

On macOS, `spawn` sets the size of `-size` on the other side of the terminal: the parent opens it with `O_NOCTTY`, sets the size there, and closes it after the start, because macOS gives EIO to a size on the master side before the other side has an open.

A signal number of `kill` is the number of the system. The names mean the same signal on Linux and macOS, but the numbers of STOP and CONT differ: 19 and 18 on Linux, 17 and 19 on macOS. Give the name to send the same signal on each system.

`ztcl::pty` does not exist on WebAssembly or on arm64 Windows, because those targets have no `exec`.

## Examples

A shell on Linux or macOS, with its output read until a marker:

```tcl
set t [ztcl::pty spawn -size {100 30} /bin/sh]
fconfigure $t -blocking 0
puts -nonewline $t "echo ready-marker\r"
flush $t
set out ""
while {[string first "ready-marker\r\n" $out] < 0} {
    append out [read $t]
    after 10
}
puts [ztcl::pty size $t]      ;# 100 30
close $t
```

The same on Windows with `cmd.exe`:

```tcl
set t [ztcl::pty spawn cmd.exe]
fconfigure $t -blocking 0
puts -nonewline $t "exit 4\r"
flush $t
while {[ztcl::pty status $t] eq "running"} { read $t; after 10 }
puts [ztcl::pty status $t]    ;# exit 4
close $t
```

## Errors

| Error text | `-errorcode` |
|---|---|
| `bad option "X": must be -cwd, -env, -isolation, or -size` | `NONE` |
| `value for "X" missing` | `NONE` |
| `bad size "X": must be {cols rows}` | `NONE` |
| `bad column count "N": must be from 1 to 10000` (32767 on Windows; also `row count`) | `NONE` |
| `-cwd needs the file capability` | `NONE` |
| `-env needs a list of names and values` | `NONE` |
| `bad environment name "X"` | `NONE` |
| `channel "X" is not a pty` | `NONE` |
| `can not find channel named "X"` | `TCL LOOKUP CHANNEL X` |
| `bad isolation "X": must be none or vm` | `TCL LOOKUP INDEX isolation` |
| `option "X" needs -isolation vm` | `NONE` |
| `ztcl::pty spawn -isolation vm needs the vm capability` | `ZTCL EXEC NOVM` |
| `the agent of the guest X has no PTY: the image needs a newer agent` | `ZTCL VM AGENT` |
| `bad signal "X": must be HUP, INT, QUIT, KILL, TERM, CONT, STOP, WINCH, or a number` | `NONE` |
| `bad option "X": must be kill, pid, resize, size, spawn, status, or tty` | `NONE` |
| `the standard input is not a terminal` (and the other errors of `tty`) | `ZTCL PTY TTY` |
| `couldn't execute "X": the embedder does not allow this program` (and the other errors of `exec`) | `ZTCL EXEC DENIED` |
| `couldn't create a pseudo console: error 0xN` (Windows) | `ZTCL PTY UNAVAILABLE` |
| `couldn't set the pty size: error 0xN` (Windows) | `NONE` |
| `ztcl::pty is not available on X yet` | `ZTCL PTY UNAVAILABLE` |
| `wrong # args: should be "ztcl::pty spawn ?-size {cols rows}? ?-cwd dir? ?-env list? program ?arg ...?"` (and the other forms) | `TCL WRONGARGS` |

## Cost

Each command is one compute unit. The program runs outside the interpreter, so its work counts against no limit of the interpreter; `exec_host.timeout_ms` is its only limit. The reads and writes of the channel cost what other channel commands cost.

## Security

- The program has the full power of the user. `ztcl::pty` is not sandboxed, as `exec` is not.
- The allowlist of `exec` applies to the program of `spawn`, before any process starts, and a file below the root folder runs only through `exec_host.allow_root`.
- `close`, the time limit, and the end of the interpreter end each process of the tree of the program.
- See [the rules of `exec`](../../SECURITY.md#the-rules-of-exec).
