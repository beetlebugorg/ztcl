# Module `ztcl::sysinfo`

`ztcl::sysinfo` reads the numbers of the host: the processors, the memory, the processes, the disks, the volumes, the network, the GPUs, the battery, and the thermal state. One call gives one sample, as `top` reads one screen.

```tcl
set before [ztcl::sysinfo sample -parts {cpu procs}]
after 1000
set now [ztcl::sysinfo sample -parts {cpu procs}]
set busy [expr {1.0 - double([dict get $now cpu total idle] - [dict get $before cpu total idle])
          / ([dict get $now cpu total user] + [dict get $now cpu total system] + [dict get $now cpu total idle]
             - [dict get $before cpu total user] - [dict get $before cpu total system] - [dict get $before cpu total idle])}]
puts [format "CPU %.1f%%" [expr {100 * $busy}]]
```

The command is not a package: it exists when the embedder turns on the capability `sysinfo`, and it is absent otherwise. The `ztcl` program turns it on with `--allow sysinfo`.

- **It only reads.** It opens no file of the root folder, sends no signal, and changes no setting. The two subcommands that change a process, `signal` and `nice`, need their own capability `signal` (see below).
- **It is off by default.** Its values depend on the host, so a script with it is no longer deterministic (rule 4 of the sandbox).
- **It shows other programs.** The list of processes has the name and the user of each process of the machine, and with `-detail` the command line of the processes of the same user. A command line can hold a secret, such as a token in an argument.

Dark Alley, a monitor of the processes in Tk, is the first user, and the sample has the shape of its record.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::sysinfo)

| Command | Description |
|---|---|
| [`ztcl::sysinfo sample ?-parts LIST? ?-gpu BOOLEAN? ?-detail PIDS? ?-interval MS?`](https://beetlebug.org/ztcl/reference/ztcl-sysinfo/sample/) | Gives one sample of the host as a dict. |
| [`ztcl::sysinfo signal PID NAME`](https://beetlebug.org/ztcl/reference/ztcl-sysinfo/signal/) | Sends a signal to a process. |
| [`ztcl::sysinfo nice PID VALUE`](https://beetlebug.org/ztcl/reference/ztcl-sysinfo/nice/) | Changes the priority of a process. |

[//]: # (end commands)

```tcl
ztcl::sysinfo sample ?-parts LIST? ?-gpu BOOLEAN? ?-detail PIDS? ?-interval MS?
ztcl::sysinfo::sample ?-parts LIST? ?-gpu BOOLEAN? ?-detail PIDS? ?-interval MS?
```

- `-parts` picks the parts of the sample. The default is each part. The key `os` is in each sample, so `-parts os` gives the OS of the host with no other read.
- `-gpu 1` adds the GPU time of each process to each GPU. The read is slow.
- `-detail PIDS` adds the command line of these processes, in the column `cmd`. The read is slow, so a monitor asks for the rows that it shows.
- `-interval MS` is the time between two samples of the caller. A backend that measures a rate itself uses it; the macOS backend reads only counters.

The call charges one compute unit for each part and one for each process.

### Signals and priorities

```tcl
ztcl::sysinfo signal PID NAME
ztcl::sysinfo nice PID VALUE
```

These two change a process, so they need the capability `signal` (`--allow signal`), apart from `sysinfo`. A monitor can show the processes with no power to end them. `ztcl::sysinfo` exists with either capability and offers the subcommands of the ones that are on. Before, a script could end a process only with `exec kill`, and `exec` gives the full power of the user.

- `signal` sends `HUP`, `INT`, `QUIT`, `KILL`, `USR1`, `USR2`, `ALRM`, `TERM`, `CONT`, `STOP`, `TSTP`, or `WINCH`, with or without `SIG`, with kill(2). On Windows `TERM` and `KILL` end the process with TerminateProcess, and each other name is an error.
- `nice` sets the nice value, from -20 to 19, with setpriority(2). On Windows it picks the nearest priority class: high, above normal, normal, below normal, or idle.

The OS decides which processes the user can reach. A PID of 0 or less is an error, because kill(2) would reach a group of processes. A child interp has the capability only when its parent has it.

## The sample

The sample is a dict. A counter stays raw and grows from the boot, so a rate needs two samples; a replay of saved samples then gives the same rates. A field that the OS cannot give is absent, and `missing` gives the reason in one line.

| Key | Keys inside | Unit |
|---|---|---|
| `os` | | `linux`, `macos`, or `windows` |
| `host` | `name`, `kernel`, `cores`, `model`, `user` | text. `user` is the user of the process that calls. |
| `uptime` | | seconds since the boot |
| `cpu` | `total`, `cores`, `kinds`, `freq`, `load` | ns for the counters, MHz for `freq` |
| `mem` | `total`, `used`, `avail`, `cached`, `swap_total`, `swap_used`, `compressed` | bytes |
| `procs` | `cols`, `rows` | a table, below |
| `disks` | for each disk: `read_b`, `write_b`, `read_ops`, `write_ops`, `busy_ns` | bytes, operations, ns |
| `fs` | for each mount point: `size`, `free`, `type`, `dev` | bytes |
| `net` | for each interface: `rx_b`, `tx_b`, `rx_pk`, `tx_pk` | bytes, packets |
| `gpus` | for each GPU: `name`, `vendor`, `busy_pct`, `mem_used`, `mem_total`, `temp_mc`, `power_mw`, `engines`, `procs` | %, bytes, mC, mW |
| `sensors` | for each sensor: `kind` (`temp`, `fan`, or `power`), `value`, `unit`, `label` | mC, rpm, mW |
| `power` | `battery {pct state power_mw}`, `energy {NAME {uj max_uj}}` | %, mW, µJ |
| `os_extra` | `linux {...}`, `macos {thermal}`, or `windows {...}` | |
| `missing` | `KEY REASON` pairs | text |

- `cpu total` and each item of `cpu cores` are dicts of CPU time in ns: `user`, `system`, `idle`, `iowait`, and `other`. macOS counts no I/O wait, so its `iowait` stays 0. On Linux `user` has the time of nice processes, and `other` has irq, softirq, and steal. `cpu kinds` gives the indexes of the performance cores and of the efficiency cores, as `{p {4 5 6 7} e {0 1 2 3}}`; a CPU with one kind of core has no `kinds`. `cpu load` is the load average of 1, 5, and 15 minutes.
- `gpus NAME engines` is a dict of the busy percent of each engine. `gpus NAME procs`, with `-gpu 1`, maps each PID to `{busy_ns NS}`, and on Linux to `{busy_ns NS mem BYTES}`.
- `power battery state` is `charging`, `discharging`, `full`, or `not charging`.
- `os_extra macos thermal` is the thermal pressure: `nominal`, `fair`, `serious`, or `critical`.
- `os_extra linux` has `psi`, the pressure of `/proc/pressure` as `{cpu {some10 F some60 F ...} memory {...} io {...}}`, and with a cgroup v2 tree `cgroups` and `units`. `cgroups` maps the path of each cgroup that has a process, and of each parent, to `cpu_ns`, `mem`, `io_r`, `io_w`, `procs`, and `unit` or `container` where the path names one. `units` maps each systemd unit of `/system.slice` and of a user manager to `cpu_ns`, `mem`, and `procs`.
- A key of `missing` is a part, such as `fs`, or a key of a part, such as `cpu.freq`.

### The process table

`procs` has the names of the columns in `cols`, and one list for each process in `rows`. A table costs much less memory than a dict for each process when a monitor keeps samples of 2,000 processes.

| Column | Unit |
|---|---|
| `pid`, `ppid` | |
| `name`, `user`, `state` | text. `state` is one letter: `R` running, `S` sleeping, `I` idle, `T` stopped, `Z` zombie. |
| `cpu_ns` | ns of CPU time since the start of the process |
| `rss`, `vsz` | bytes |
| `threads`, `nice` | |
| `start` | ns from the boot to the start of the process |
| `energy_nj` | nJ of energy since the start of the process (macOS) |
| `read_b`, `write_b` | bytes of disk I/O since the start of the process (macOS) |
| `cgroup` | the path of the cgroup v2 of the process (Linux) |
| `cmd` | the command line, for the processes of `-detail` |

A cell that the OS refuses is empty. On macOS a process of another user gives its PID, parent, name, user, and state, and the start for each user; its CPU time, memory, threads, nice, energy, and disk I/O need root, and `missing` has the key `procs.cpu_ns` when a row lacks them. On Linux each user reads the `stat` of each process, so each row has its numbers.

## Each OS

| OS | State | Source of the numbers |
|---|---|---|
| macOS | ztcl#1414 | `proc_pidinfo`, `proc_pid_rusage`, `host_processor_info`, `host_statistics64`, sysctl, `getfsstat`, `NET_RT_IFLIST2`, IOKit for the disks, the GPUs, and the battery, and `notify_get_state` for the thermal pressure |
| Linux | ztcl#1413 | `/proc/stat`, `/proc/PID/stat`, the owner of `/proc/PID`, `/proc/PID/cgroup`, `/proc/meminfo`, `/proc/diskstats`, `/proc/self/mountinfo` and `statfs`, `/proc/net/dev`, `/proc/pressure`, the cgroup v2 tree, and `/sys/class` for the cards, the sensors, the battery, and RAPL; with `-gpu`, the DRM fdinfo of each process |
| Windows | ztcl#1415 | none yet: a sample gives `os` and a reason for each other part |

With no backend for the OS, a sample has only `os` and `missing`, and `missing` has a key for each part that `-parts` asked for. So a caller tests for a backend with one cheap call:

```tcl
set has_backend [dict exists [ztcl::sysinfo sample -parts cpu] cpu]
```

On macOS these parts are in `missing`:

| Key | Reason |
|---|---|
| `cpu.freq` | macOS has no public interface for the clock of a core. |
| `gpus.mem_total` | The GPU of a Mac shares the memory of the system. |
| `gpus.temp_mc`, `sensors.soc` | The temperatures of the chip are only in a private API. |
| `power.energy` | The power of each part needs `powermetrics`, which needs root. |
| `os_extra.launchd` | No public API lists the launchd jobs. |
| `power.battery` | On a Mac with no battery. |

On Linux these parts can be in `missing`:

| Key | Reason |
|---|---|
| `gpus.nvidia` | The numbers of an NVIDIA card need NVML (ztcl#1416). The card is in `gpus` with its name and `reason`. |
| `units.state` | The state of a systemd unit needs D-Bus (ztcl#1417). |
| `power.energy` | Since Linux 5.10 only root reads `energy_uj` of RAPL, unless a udev rule gives a group read access. |
| `cpu.freq`, `sensors`, `gpus`, `power.battery` | On a machine with no cpufreq, hwmon chip, card, or battery, as a virtual machine. |
| `os_extra.psi`, `os_extra.cgroups` | On a kernel with no PSI, or with no cgroup v2 tree. |

## Errors

| Message | `-errorcode` |
|---|---|
| `bad option "-bogus": must be -parts, -gpu, -detail, or -interval` | `TCL LOOKUP INDEX option` |
| `bad part "disk": must be os, host, uptime, ...` | `ZTCL SYSINFO PART` |
| `bad interval "-1": must be 0 or more` | `NONE` |
| `unknown or ambiguous subcommand "nope": must be sample` | `TCL LOOKUP SUBCOMMAND nope` |
| `bad process id "0": must be a process id greater than 0` | `ZTCL SYSINFO PID` |
| `bad signal "FOO": must be HUP, INT, ...` | `ZTCL SYSINFO SIGNAL` |
| `bad nice value "20": must be from -20 to 19` | `ZTCL SYSINFO NICE` |
| `no such process "4242"` | `POSIX ESRCH {no such process}` |
| `not permitted to signal process "1"` | `POSIX EPERM {not owner}` |
