# The command reference: ztcl::sysinfo. The format is in
# docs/dev/reference-format.md.

command ztcl::sysinfo {
    area ztcl
    since 1.0.0-beta.10
    capability sysinfo
    flags {--allow sysinfo}
    synopsis {ztcl::sysinfo SUBCOMMAND ?ARG ...?}
    summary {Reads the processors, the memory, the processes, the disks, the network, the GPUs, and the battery of the host.}
    description {
        The numbers of the machine for a monitor such as top. One call of `sample` gives one sample as a dict. The counters stay raw and grow from the boot, so the caller computes each rate from two samples. A field that the OS cannot give is absent, and the key `missing` gives the reason.

        The command is not a package: it exists when the embedder turns on the capability `sysinfo`, and it is absent otherwise. It only reads, and it reads no file of the root folder. Its values depend on the host, so the capability is off by default. The list of processes shows the names of the other programs of the user, and with `-detail` their command lines.

        The subcommands `signal` and `nice` change a process. They need the capability `signal`, apart from `sysinfo`, so a monitor can read the processes with no power to end them. `ztcl::sysinfo` exists with either capability and offers the subcommands of the ones that are on.

        macOS and Linux have a backend today. On Windows a sample gives `os` and a reason for each other field, until its backend ships (ztcl#1415).

        `ztcl::sysinfo::sample` is the same command as `ztcl::sysinfo sample`. A unique prefix of a subcommand names the subcommand. An unknown or ambiguous subcommand gives `TCL LOOKUP SUBCOMMAND` with the word at the end.
    }
    returns {The result of the subcommand.}
    page modules/sysinfo/
    see {ztcl::meter ztcl::gc}
    example {dict exists [ztcl::sysinfo sample -parts os] os} 1
    example {expr {[dict get [ztcl::sysinfo sample -parts os] os] in {linux macos windows}}} 1
    error {ztcl::sysinfo nope} {unknown or ambiguous subcommand "nope": must be sample} {TCL LOOKUP SUBCOMMAND nope}
    error {ztcl::sysinfo} {wrong # args: should be "ztcl::sysinfo subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand sample {
        synopsis {ztcl::sysinfo sample ?-parts LIST? ?-gpu BOOLEAN? ?-detail PIDS? ?-interval MS?}
        summary {Gives one sample of the host as a dict.}
        description {
            Gives a dict with the key `os` (`linux`, `macos`, or `windows`), the key `missing`, and each part of `-parts` that the OS gives. The parts and their units are in [the module page](modules/sysinfo/#the-sample): CPU time in ns, bytes, packets, mC, mW, and MHz.

            `procs` is a table of two keys: `cols`, the names of the columns, and `rows`, one list for each process. A cell that the OS refuses, such as the memory of a process of another user, is empty.

            `missing` is a dict of the reasons: its key is a part, such as `fs`, or a key of a part, such as `cpu.freq`.

            The call charges one compute unit for each part and one for each process.
        }
        returns {The dict of the sample.}
        example {dict keys [ztcl::sysinfo sample -parts os]} {os missing}
        example {dict exists [ztcl::sysinfo s -parts os] os} 1
        error {ztcl::sysinfo sample -bogus 1} {bad option "-bogus": must be -parts, -gpu, -detail, or -interval} {TCL LOOKUP INDEX option}
        error {ztcl::sysinfo sample -gpu} {wrong # args: should be "ztcl::sysinfo sample ?-parts list? ?-gpu boolean? ?-detail pids? ?-interval ms?"} {TCL WRONGARGS}
        option -parts {
            type list
            value LIST
            default {all the parts}
            summary {The parts of the sample.}
            description {
                The parts to read: `host`, `uptime`, `cpu`, `mem`, `procs`, `disks`, `fs`, `net`, `gpus`, `sensors`, `power`, and `os_extra`. The key `os` is in each sample, so `-parts os` gives the OS with no other read.
            }
            example {dict get [ztcl::sysinfo sample -parts os] missing} {}
            error {ztcl::sysinfo sample -parts disk} {bad part "disk": must be os, host, uptime, cpu, mem, procs, disks, fs, net, gpus, sensors, power, or os_extra} {ZTCL SYSINFO PART}
        }
        option -gpu {
            type boolean
            value BOOLEAN
            default 0
            summary {Adds the GPU time of each process.}
            description {
                With a true value, each GPU of `gpus` gets the key `procs`: a dict of each process that has used the GPU, with its GPU time `busy_ns`. The read is slow, so it is off by default.
            }
            example {dict exists [ztcl::sysinfo sample -parts os -gpu 1] os} 1
            error {ztcl::sysinfo sample -gpu maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        option -detail {
            type list
            value PIDS
            default {}
            summary {Adds the command line of these processes.}
            description {
                The column `cmd` of each process of the list gets its command line, with the words joined by spaces. The column is empty for the other processes, and for a process of another user. The read is slow, so a monitor asks for the processes that it shows.
            }
            example {llength [dict keys [ztcl::sysinfo sample -parts os -detail {1 2}]]} 2
            error {ztcl::sysinfo sample -detail {1 x}} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -interval {
            type integer
            value MS
            default 1000
            summary {The time between two samples of the caller.}
            description {
                A backend that measures a rate itself, over the time between two calls, uses it. The macOS backend reads only counters, and needs none.
            }
            example {dict exists [ztcl::sysinfo sample -parts os -interval 500] os} 1
            error {ztcl::sysinfo sample -interval -1} {bad interval "-1": must be 0 or more} NONE
        }
    }

    subcommand signal {
        capability signal
        flags {--allow sysinfo,signal}
        synopsis {ztcl::sysinfo signal PID NAME}
        summary {Sends a signal to a process.}
        description {
            Sends the signal NAME to the process PID with kill(2). NAME is `HUP`, `INT`, `QUIT`, `KILL`, `USR1`, `USR2`, `ALRM`, `TERM`, `CONT`, `STOP`, `TSTP`, or `WINCH`, with or without `SIG`, in any case, so a script means the same signal on Linux and macOS.

            The OS decides which processes the user can reach: a process of another user gives `POSIX EPERM`, and a process that does not exist gives `POSIX ESRCH`. A PID of 0 or less is an error, because kill(2) would send the signal to a group of processes.

            Windows has no signals: `TERM` and `KILL` end the process with TerminateProcess, and each other name is an error.

            `ztcl::sysinfo::signal` is the same command.
        }
        returns {An empty string.}
        example {
            catch {ztcl::sysinfo signal 2147483647 CONT} msg opts
            lrange [dict get $opts -errorcode] 0 1
        } {POSIX ESRCH} -note {No process has the largest process id, so kill(2) finds none. A process that exists and that the user owns gets the signal, and the result is an empty string.} -platform unix
        error {ztcl::sysinfo signal 0 TERM} {bad process id "0": must be a process id greater than 0} {ZTCL SYSINFO PID}
        error {ztcl::sysinfo signal 1 FOO} {bad signal "FOO": must be HUP, INT, QUIT, KILL, USR1, USR2, ALRM, TERM, CONT, STOP, TSTP, or WINCH} {ZTCL SYSINFO SIGNAL}
        error {ztcl::sysinfo signal 1} {wrong # args: should be "ztcl::sysinfo::signal pid name"} {TCL WRONGARGS}
    }

    subcommand nice {
        capability signal
        flags {--allow sysinfo,signal}
        synopsis {ztcl::sysinfo nice PID VALUE}
        summary {Changes the priority of a process.}
        description {
            Sets the nice value of the process PID to VALUE, from -20 (the most time) to 19 (the least), with setpriority(2). A user can only raise the value of a process; a lower value needs root and gives `POSIX EPERM` otherwise.

            On Windows the value picks the priority class that is nearest: high for -20 to -15, above normal for -14 to -1, normal for 0, below normal for 1 to 14, and idle for 15 to 19. The class of real time is never given.

            `ztcl::sysinfo::nice` is the same command.
        }
        returns {An empty string.}
        example {
            catch {ztcl::sysinfo nice 2147483647 19} msg opts
            lrange [dict get $opts -errorcode] 0 1
        } {POSIX ESRCH} -note {No process has the largest process id, so setpriority(2) finds none. For a process of the user, a higher value works, and the result is an empty string.}
        error {ztcl::sysinfo nice 1 20} {bad nice value "20": must be from -20 to 19} {ZTCL SYSINFO NICE}
        error {ztcl::sysinfo nice -5 0} {bad process id "-5": must be a process id greater than 0} {ZTCL SYSINFO PID}
    }
}
