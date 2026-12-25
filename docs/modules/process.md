# `ztcl::process`

`ztcl::process wait` waits for a background process and gives its exit code and its peak memory. It replaces `time -f %M` in a script. The command is there with the capability `exec`, in each Tcl release, with no `package require`.

```tcl
set pid [exec cc -c big.c > cc.log 2>@1 &]
set r [ztcl::process wait $pid]
puts "exit [dict get $r code], [expr {[dict get $r peak] / 1048576}] MiB"
```

## Commands

[//]: # (commands ztcl::process)
[//]: # (end commands)

`ztcl::process wait ?-timeout MS? PID` takes the id of a process of `exec ... &` or of `open "|..."`. It gives a dict:

| Key | Description |
|---|---|
| `state` | `exited`, `killed`, or `running`. `running` comes only when `-timeout` ends first, and then the dict has no other key. |
| `code` | The exit code of an `exited` process. |
| `signal` | The name of the signal of a `killed` process, such as `SIGKILL`. |
| `peak` | The peak resident set in bytes. |

The wait obeys the compute limit, a cancel, and the time limit of `exec`. A pid of another process is an error with the code `ZTCL PROCESS PID`.

An `exec` drops the ended processes from [`tcl::process`](../reference/tcl-process.tcl). `ztcl::process wait` still knows the last 256 of them, so a script can start several programs and wait for them in any order. A wait for an older one is an error. The wait and the `close` of a channel of `open "|..."` give the same exit code, in each order.

## The peak

The count comes from the system: `getrusage` on Linux and macOS, and the peak working set on Windows. It is for the process itself and, on Linux and macOS, for the largest of its children that it waited for. It is not a sum.

On Linux the kernel starts the count of a program with the memory of the process that started it. So the peak of a small program is about the memory that ztcl had at that time. Measure a small program from a small script.
