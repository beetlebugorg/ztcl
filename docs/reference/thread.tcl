# The command reference: thread. The format is in
# docs/dev/reference-format.md.

command thread {
    area threads
    since 1.0.0-beta.1
    capability thread
    flags {--allow thread}
    synopsis {thread::COMMAND ?ARG ...?}
    summary {The commands of the thread package: threads that each run one interpreter and talk with messages.}
    description {
        The commands of the `thread` package. A thread is one interpreter that runs a script on a thread of the system, with its own limits. Threads share no interpreter data: they talk with messages, and `thread::send` runs a script in another thread and gives its result. A value crosses as a copy that keeps its kind, so a list of numbers stays a list of numbers.

        Each command is a command of its own in the namespace `thread`, such as `thread::create`. There is no ensemble `thread`: this reference gives each command a page under `thread`.

        The commands exist only with the capability `thread`, which only an embedder can turn on. The `ztcl` program flag is `--allow thread`. With the capability on, a script is not deterministic: the order of the events of two threads depends on the system.

        A thread id has the form `tid0x` and a hex counter, such as `tid0x2`. The main thread of a group, the host interpreter, is `tid0x1`. Each thread that a script makes joins the group of its creator, with the shared variables of `tsv`, the pools of `tpool`, and the mutexes and conditions. Each thread gets the limits of the group: `max_threads`, the compute limit and the memory limit of one thread, and the totals of the group. A thread that passes a limit stops alone. [Threads](threads/) is the guide, with the limits and the levels of isolation.

        An error of a script of `thread::send` goes to the sender. An error that no sender gets, such as an error of the script of `thread::create`, goes to the proc of `thread::errorproc`, or to the output as `Error from thread ID` and the error info. A bad thread id gives `invalid thread handle`, and an id with no thread gives `thread "ID" does not exist`, each with `-errorcode NONE`.

        Some pages run their examples with more flags of the `ztcl` program: `--allow event` for `vwait`, `--allow meter` for `-meter`, and `--allow channels,file` for the commands of the channels.
    }
    returns {The result of the command.}
    names {thread::attach thread::broadcast thread::cancel thread::cond thread::configure thread::create thread::detach thread::errorproc thread::eval thread::exists thread::exit thread::id thread::join thread::mutex thread::names thread::preserve thread::release thread::rwmutex thread::send thread::transfer thread::unwind thread::wait}
    see {tsv tpool interp vwait}
    difference {The levels of `-isolation` and the options `-guest`, `-files`, `-write`, `-caps`, `-compute`, `-memory`, `-stack`, and `-meter` of `thread::create` are from ztcl. See [Threads](threads/#isolated-threads).}
    difference {No value is shared by pointer: a message, a result, and each value of `tsv` and `tpool` cross as a deep copy.}
    difference {The package `ttrace`, `tsv::array bind`, and the wait of `thread::broadcast` for `-eventmark` are absent.}
    difference {`thread::cancel` reaches a thread that runs in a child interpreter only when the call into the child returns.}
    example {
        set t [thread::create {proc sq x {expr {$x * $x}}; thread::wait}]
        thread::send $t {sq 12}
    } 144
    example {thread::id} tid0x1 -note {The main thread of the group.}
    example {
        set t [thread::create -joinable {expr {6 * 7}}]
        thread::join $t
    } 0
    error {thread::send tid0x99 {expr 1}} {thread "tid0x99" does not exist} NONE
    error {thread::send nothread {expr 1}} {invalid thread handle "nothread"} NONE

    subcommand create {
        synopsis {thread::create ?-joinable? ?-preserved? ?-isolation LEVEL? ?-guest GUEST? ?-files host|root? ?-write PATHS? ?-caps LIST? ?-compute UNITS? ?-memory BYTES? ?-stack BYTES? ?-meter NAME? ?--? ?SCRIPT?}
        summary {Starts a new thread that runs a script, and gives its id.}
        description {
            The command `thread::create` starts a thread with a new interpreter, waits until the interpreter exists, and gives the id of the thread. The thread runs SCRIPT. At the end of SCRIPT the thread ends, unless SCRIPT calls `thread::wait`, which serves the messages of other threads until a release. With no SCRIPT, the thread runs `thread::wait`, so it waits for messages.

            A new thread has the capabilities of its creator, the JIT options of its creator, and the settings of its collector. Its compute limit and memory limit are the limits of one thread of the group. An error of SCRIPT goes to the proc of `thread::errorproc`, or to the output.

            The options come before SCRIPT. The parse of the options stops at the first word that is not an option, so a word such as `-bogus` is the script. `--` ends the options. The examples of this page run with `--allow thread --allow meter`.
        }
        returns {The id of the new thread, such as `tid0x2`.}
        flags {--allow meter}
        see {{thread send} {thread join} {thread release}}
        argument SCRIPT {
            type script
            optional
            summary {The script of the thread, or none for a thread that waits for messages.}
        }
        example {thread::create {expr 1}} tid0x2 -note {The first thread after the main thread. It ends at the end of its script.}
        example {
            set t [thread::create {set ::n 1; thread::wait}]
            set r [thread::send $t {incr ::n}]
            thread::release $t
            set r
        } 2 -note {The release ends the wait of the thread, so the thread ends.}
        example {
            set t [thread::create -- {thread::wait}]
            set r [thread::exists $t]
            thread::release $t
            set r
        } 1
        error {thread::create a b} {wrong # args: should be "thread::create ?-joinable? ?script?"} {TCL WRONGARGS}
        option -joinable {
            type flag
            summary {Makes a thread that `thread::join` can wait for.}
            description {Another thread can wait for the end of the thread with `thread::join`, which gives its exit status. A thread that is not joinable cannot be joined.}
            example {
                set t [thread::create -joinable {thread::exit 3}]
                thread::join $t
            } 3
            error {thread::join tid0x99} {cannot join thread tid0x99} NONE -note {The id names no joinable thread.}
        }
        option -preserved {
            type flag
            summary {Starts the thread with a reference count of 1.}
            description {The thread starts with one reference, as after one `thread::preserve`, so one `thread::release` ends its `thread::wait`. With no option, the count starts at 0.}
            example {
                set t [thread::create -preserved]
                set r [thread::preserve $t]
                thread::release $t
                thread::release $t
                set r
            } 2
            noerrors {A flag has no value to check.}
        }
        option -isolation {
            value LEVEL
            type {one of interp, process, vm}
            default interp
            summary {Chooses where the interpreter of the thread runs.}
            description {
                `interp` runs the thread in this process. `process` runs it in a child process of the `ztcl` program, in the sandbox of the system: a crash or a bad C package in the child ends only the child. `vm` runs it in a guest of `ztcl::vm` and needs the capability `vm`. The levels `wasm` and `vm-confidential` give `ZTCL ISOLATION LEVEL`.

                A thread of the level `process` works with `thread::send`, the errors, `thread::cancel`, `thread::release`, `thread::exit`, `thread::join`, `tsv`, and the mutexes, as a thread of the level `interp` does. Each `tsv` command and each lock of the child is a round trip to the parent. A thread that the child creates is not available in this version. [Isolated threads](threads/#isolated-threads) has the sandbox of each system.

                The level `process` needs the sandbox features of the system: on Linux, user namespaces, a delegated cgroup, and Landlock. A system without one gives `ZTCL ISOLATION LEVEL` with the name of the missing feature, so the examples of this page do not use the level.
            }
            choice interp {A thread in this process: the default.}
            choice process {A thread in a child process, in the sandbox of the system.}
            choice vm {A thread in a guest of `ztcl::vm`, with the capability `vm`.}
            example {
                set t [thread::create -isolation interp {thread::wait}]
                set r [thread::send $t {expr {2 + 2}}]
                thread::release $t
                set r
            } 4
            error {thread::create -isolation bogus {}} {bad isolation level "bogus": must be interp, process, or vm} NONE
            error {thread::create -isolation vm {}} {the level vm needs the vm capability} {ZTCL ISOLATION LEVEL}
            error {thread::create -isolation wasm {}} {the isolation level wasm is not available yet} {ZTCL ISOLATION LEVEL}
        }
        option -guest {
            value GUEST
            type {one of linux, unikernel}
            default linux
            summary {Chooses the guest of a thread of the level vm.}
            description {`linux` is a Linux guest with the `ztcl` program as its first process. `unikernel` is the ztcl unikernel, which has no files, sockets, or processes. The option needs `-isolation vm`.}
            choice linux {A Linux guest: the default.}
            choice unikernel {The ztcl unikernel.}
            example {
                catch {thread::create -guest unikernel {}} m
                set m
            } {-guest needs -isolation vm}
            error {thread::create -guest bogus {}} {bad guest "bogus": must be linux or unikernel} NONE
            error {thread::create -guest unikernel {}} {-guest needs -isolation vm} NONE
        }
        option -files {
            value MODE
            type {one of host, root}
            default root
            summary {Gives a thread of the level process the files of the host or the root folder.}
            description {
                With `root`, the child process sees the root folder of its creator. With `host`, it sees the files of the host, and the other parts of the sandbox stay: the child process, its limits, and its network and process limits. `-files host` needs `-isolation process` and a creator in host mode. A creator in host mode with the capability `file` or channels gets `ZTCL ISOLATION HOSTFILES` from `-isolation process` with no `-files host`.
            }
            choice root {The root folder of the creator: the default.}
            choice host {The files of the host.}
            example {
                set t [thread::create -joinable -files root {expr 1}]
                thread::join $t
            } 0
            error {thread::create -files bogus {}} {bad files mode "bogus": must be host or root} NONE
            error {thread::create -files host {}} {-files host needs -isolation process} NONE
        }
        option -write {
            value PATHS
            type {list of absolute paths}
            since 1.0.0-beta.4
            summary {Lists the only paths that a process thread and its programs can change.}
            description {For a thread of the level `process` with `-files host` and the capability `exec`: the thread and its programs can change only the files below the listed paths, on Linux and macOS. Each path must be absolute. The option needs `-files host`.}
            example {
                catch {thread::create -write /tmp {}} m
                set m
            } {-write needs -files host}
            error {thread::create -write /tmp {}} {-write needs -files host} NONE
            error {thread::create -isolation process -write relative {}} {bad write path "relative": must be an absolute path} NONE
        }
        option -caps {
            value LIST
            type {list of capability names}
            summary {Gives the thread only the listed capabilities.}
            description {The thread gets only the capabilities of LIST, and each one must be a capability of the creator. A thread with no `thread` in LIST has no `thread::*` and `tsv::*` commands. With no SCRIPT, such a thread still serves the messages of other threads, and it cannot send a script to another thread.}
            example {
                set t [thread::create -caps {}]
                set r [thread::send $t {info commands thread::*}]
                thread::release $t
                set r
            } {}
            example {
                set t [thread::create -caps thread]
                set r [thread::send $t {llength [info commands tsv::*]}]
                thread::release $t
                set r
            } 27
            error {thread::create -caps bogus {}} {unknown capability "bogus"} {THREAD CAPS}
            error {thread::create -caps file {}} {the creator has no capability "file"} {THREAD CAPS}
        }
        option -compute {
            value UNITS
            type {integer, 0 or more}
            summary {Caps the compute units of the thread.}
            description {The compute limit of the thread is the smaller of UNITS and the compute limit of one thread of the group. A script of the thread that passes it stops with `compute limit reached` and the code `THREAD STOPPED`, and the thread ends. See [the compute limit](limits/#the-compute-limit).}
            example {
                set t [thread::create -compute 100000]
                set r [thread::send $t {expr {6 * 7}}]
                thread::release $t
                set r
            } 42
            error {
                set t [thread::create -compute 1000]
                thread::send $t {while 1 {}}
            } {compute limit reached} {THREAD STOPPED}
            error {thread::create -compute -5 {}} {bad compute limit "-5": must be 0 or more} NONE
            error {thread::create -compute x {}} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -memory {
            value BYTES
            type {integer, 1 or more}
            summary {Caps the heap bytes of the thread.}
            description {The memory limit of the thread is the smallest of BYTES, the memory limit of one thread of the group (`--thread-mem`), and the memory limit of its creator, so a thread never gets more than the script that made it. It works at each isolation level. A script of the thread that passes it stops with `the thread used too much memory: its limit is -memory of thread::create, or --thread-mem`, and the thread ends. See [the memory limit](limits/#the-memory-limit).}
            example {
                set t [thread::create -memory 4000000]
                set r [thread::send $t {string length [string repeat x 1000000]}]
                thread::release $t
                set r
            } 1000000
            error {
                set t [thread::create -memory 4000000]
                thread::send $t {set s x; while 1 {append s $s}}
            } {the thread used too much memory: its limit is -memory of thread::create, or --thread-mem} {THREAD STOPPED}
            error {thread::create -memory 0 {}} {bad memory limit "0": must be 1 or more} NONE
            error {thread::create -memory x {}} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -stack {
            value BYTES
            type {integer, from 262144 to 67108864 (8388608 on WebAssembly)}
            summary {Sets the native stack of the thread.}
            description {The stack of the thread, for the level `interp`. The default is 8 MiB (8388608). The system commits a page of the stack at its first use, so a stack costs memory only for the depth that the scripts reach: a script of the tests of ztcl uses about 12 KB. The nested scripts of the thread can use half of the stack, at most 5 MiB; deeper, a script gets `too many nested evaluations (infinite loop?)`, and the thread goes on. A smaller stack leaves more address space for many threads, on a 32-bit system and on the web.}
            example {
                set t [thread::create -stack 262144]
                set r [thread::send $t {expr {6 * 7}}]
                thread::release $t
                set r
            } 42
            error {
                set t [thread::create -stack 262144]
                thread::send $t {proc r {n} {r [expr {$n + 1}]}; r 0}
            } {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}
            error {thread::create -stack 1000 {}} {bad stack size "1000": must be from 262144 to 67108864} NONE
            error {thread::create -stack 262144 -isolation process {}} {-stack needs -isolation interp} NONE
        }
        option -meter {
            value NAME
            type {meter name}
            summary {Counts the thread in a meter of ztcl::meter.}
            description {The thread counts its compute units, time, memory, and input and output in the meter NAME of [ztcl::meter](modules/meter/), and a NAME with no meter makes one. The option needs the capability `meter`. Without it, `-meter` is not an option: it is the script, and the next word is an extra argument.}
            example {
                set t [thread::create -joinable -meter m {expr 1}]
                thread::join $t
                dict get [ztcl::meter get m] threads
            } {interp 1 process 0}
            noerrors {With the capability `meter`, each NAME is valid, and a NAME with no meter makes one.}
        }
    }

    subcommand send {
        synopsis {thread::send ?-async? ?-head? ID SCRIPT ?VARNAME?}
        summary {Runs a script in another thread and gives its result.}
        description {
            The command `thread::send` puts SCRIPT in the queue of the thread ID, and the thread runs it at the global level. With no `-async`, the sender waits for the result and gives it, or the error of the script with its `-errorcode`. While it waits, the sender runs the scripts that other threads send to it, so two threads that send to each other do not deadlock. A send to the calling thread runs the script at once.

            With VARNAME, the result goes to the variable, and the command gives the return code of the script: 0 for a result, and 1 for an error with the message in the variable.

            A send that waits gives `target thread died` with the code `THREAD DIED` when its target ends first. The examples of this page run with `--allow thread --allow event`.
        }
        returns {The result of the script, the return code with VARNAME, or an empty string with `-async`.}
        flags {--allow event}
        see {{thread broadcast} {thread create} vwait}
        argument ID {
            type {thread id}
            summary {The thread that runs the script.}
        }
        argument SCRIPT {
            type script
            summary {The script to run in the thread.}
        }
        argument VARNAME {
            type {variable name}
            optional
            summary {The variable of the result.}
        }
        example {
            set t [thread::create]
            thread::send $t {expr {6 * 7}}
        } 42
        example {
            set t [thread::create]
            list [thread::send $t {error boom} r] $r
        } {1 boom}
        example {
            set t [thread::create]
            catch {thread::send $t {error boom {} {MY CODE}}} m o
            dict get $o -errorcode
        } {MY CODE}
        example {thread::send [thread::id] {expr {2 + 2}}} 4 -note {A send to the calling thread runs at once.}
        error {thread::send} {wrong # args: should be "thread::send ?-async? ?-head? id script ?varName?"} {TCL WRONGARGS}
        error {thread::send tid0x99 {expr 1}} {thread "tid0x99" does not exist} NONE
        error {
            set t [thread::create]
            thread::send $t {error boom}
        } boom NONE
        option -async {
            type flag
            summary {Queues the script and does not wait for its result.}
            description {The command gives an empty string at once. With VARNAME, the variable gets the result later, in the event loop of the sender, so a `vwait` on it waits for the result. With no VARNAME, an error of the script goes to the proc of `thread::errorproc` or to the output. With `-eventmark` on the target, the send waits while the queue of the target is full.}
            example {
                set t [thread::create]
                thread::send -async $t {set ::x 5}
                thread::send $t {set ::x}
            } 5
            example {
                set t [thread::create]
                thread::send -async $t {expr {3 * 3}} v
                vwait v
                set v
            } 9
            error {thread::send -async} {wrong # args: should be "thread::send ?-async? ?-head? id script ?varName?"} {TCL WRONGARGS}
        }
        option -head {
            type flag
            summary {Puts the script at the head of the queue of the target.}
            description {The script goes before the scripts that wait in the queue of the target. A script that already runs ends first.}
            example {
                set t [thread::create]
                thread::send -head $t {expr 1}
            } 1
            noerrors {A flag has no value to check.}
        }
    }

    subcommand broadcast {
        synopsis {thread::broadcast SCRIPT}
        summary {Sends a script to each other thread of the group.}
        description {The command `thread::broadcast` sends SCRIPT with `-async` to each thread of the group except the calling thread, and gives an empty string at once. An error of the script in a thread goes to the proc of `thread::errorproc` or to the output.}
        returns {An empty string.}
        see {{thread send}}
        argument SCRIPT {
            type script
            summary {The script for each other thread.}
        }
        example {
            set t [thread::create]
            thread::broadcast {set ::b 1}
            thread::send $t {set ::b}
        } 1
        example {thread::broadcast {set ::b 1}} {} -note {With no other thread, the script goes nowhere.}
        error {thread::broadcast} {wrong # args: should be "thread::broadcast script"} {TCL WRONGARGS}
    }

    subcommand wait {
        synopsis {thread::wait}
        summary {Serves the messages of the thread until a release ends it.}
        description {
            The command `thread::wait` runs the event loop of the thread: it runs each script that other threads send, until the reference count of the thread goes to 0 with `thread::release` or `thread::unwind`. Then it returns, and the rest of the script of the thread runs. In the main thread it returns when no other thread has work: a message in its queue, a script that runs, a timer, or a channel with a handler. A thread without the capability `event` runs only its queue.

            A thread with no script of `thread::create` runs `thread::wait`. In the main thread, `thread::wait` waits with no end unless another thread releases the main thread, so call it only in a thread.
        }
        returns {An empty string.}
        see {{thread release} {thread unwind} vwait}
        example {
            set t [thread::create {set ::n 1; thread::wait}]
            thread::send $t {incr ::n}
        } 2
        example {
            set t [thread::create -joinable {thread::wait; thread::exit 5}]
            thread::release $t
            thread::join $t
        } 5 -note {After the release, the script goes on after thread::wait.}
        error {thread::wait x} {wrong # args: should be "thread::wait"} {TCL WRONGARGS}
    }

    subcommand id {
        synopsis {thread::id}
        summary {Gives the id of the calling thread.}
        description {The command `thread::id` gives the id of the thread that runs it. The main thread of a group is `tid0x1`.}
        returns {A thread id.}
        see {{thread names}}
        example {thread::id} tid0x1
        example {
            set t [thread::create]
            expr {[thread::send $t thread::id] eq $t}
        } 1
        error {thread::id x} {wrong # args: should be "thread::id"} {TCL WRONGARGS}
    }

    subcommand names {
        synopsis {thread::names}
        summary {Gives the ids of the threads of the group.}
        description {The command `thread::names` gives the id of each thread of the group that runs, with the main thread, in no set order. The workers of the pools of `tpool` are not in the list.}
        returns {A list of thread ids.}
        see {{thread id} {thread exists}}
        example {thread::names} tid0x1
        example {
            thread::create
            lsort [thread::names]
        } {tid0x1 tid0x2}
        error {thread::names x} {wrong # args: should be "thread::names"} {TCL WRONGARGS}
    }

    subcommand exists {
        synopsis {thread::exists ID}
        summary {Tests if a thread runs.}
        description {The command `thread::exists` gives 1 when the thread ID runs in the group, and 0 for a thread that ended or never existed.}
        returns {1 or 0.}
        see {{thread names}}
        argument ID {
            type {thread id}
            summary {The thread to test.}
        }
        example {thread::exists [thread::id]} 1
        example {thread::exists tid0x99} 0
        example {
            set t [thread::create]
            thread::release -wait $t
            thread::exists $t
        } 0
        error {thread::exists} {wrong # args: should be "thread::exists id"} {TCL WRONGARGS}
    }

    subcommand join {
        synopsis {thread::join ID}
        summary {Waits for the end of a joinable thread and gives its exit status.}
        description {
            The command `thread::join` waits until the thread ID ends and gives its exit status: the status of `thread::exit`, 0 for the end of its script, or 1 for an error. The thread must come from `thread::create -joinable`. While it waits, the caller runs the scripts that other threads send to it.
        }
        returns {The exit status, an integer.}
        see {{thread create} {thread exit}}
        argument ID {
            type {thread id}
            summary {A joinable thread.}
        }
        example {
            set t [thread::create -joinable {expr 1}]
            thread::join $t
        } 0
        example {
            set t [thread::create -joinable {thread::exit 3}]
            thread::join $t
        } 3
        example {
            set t [thread::create -joinable]
            thread::release $t
            thread::join $t
        } 0
        error {thread::join} {wrong # args: should be "thread::join id"} {TCL WRONGARGS}
        error {thread::join tid0x99} {cannot join thread tid0x99} NONE
    }

    subcommand preserve {
        synopsis {thread::preserve ?ID?}
        summary {Adds one to the reference count of a thread.}
        description {The command `thread::preserve` adds one to the reference count of the thread ID, or of the calling thread, and gives the new count. A new thread has the count 0, or 1 with `-preserved`. Each `thread::release` subtracts one, and at 0 the `thread::wait` of the thread returns.}
        returns {The new reference count.}
        see {{thread release}}
        argument ID {
            type {thread id}
            optional
            summary {The thread, by default the calling thread.}
        }
        example {
            set t [thread::create]
            thread::preserve $t
            thread::preserve $t
        } 2
        error {thread::preserve tid0x99} {thread "tid0x99" does not exist} NONE
        error {thread::preserve nothread} {invalid thread handle "nothread"} NONE
    }

    subcommand release {
        synopsis {thread::release ?-wait? ?ID?}
        summary {Subtracts one from the reference count of a thread.}
        description {
            The command `thread::release` subtracts one from the reference count of the thread ID, or of the calling thread, and gives the new count. The count does not go below 0. At 0, the `thread::wait` of the thread returns, and the thread ends at the end of its script. A release of the main thread changes its count and does not end it.
        }
        returns {The new reference count.}
        see {{thread preserve} {thread wait} {thread unwind}}
        argument ID {
            type {thread id}
            optional
            summary {The thread, by default the calling thread.}
        }
        example {
            set t [thread::create]
            thread::preserve $t
            thread::preserve $t
            thread::release $t
        } 1
        example {
            set t [thread::create]
            thread::release $t
        } 0
        error {thread::release tid0x99} {thread "tid0x99" does not exist} NONE
        option -wait {
            type flag
            summary {Waits for the end of the thread when the count goes to 0.}
            description {When the count goes to 0, the command waits until the thread ends. While it waits, the caller runs the scripts that other threads send to it.}
            example {
                set t [thread::create]
                thread::release -wait $t
                thread::exists $t
            } 0
            noerrors {A flag has no value to check.}
        }
    }

    subcommand cancel {
        synopsis {thread::cancel ?-unwind? ID ?RESULT?}
        summary {Stops the script that runs in a thread.}
        description {
            The command `thread::cancel` stops the script that runs in the thread ID at its next safe point, with the error `eval canceled`, or with RESULT as the message. A `catch` in the script can catch that error, and the thread keeps serving messages. A cancel of a thread that runs no script has no effect. The main thread cannot be the target.

            A thread that runs in a child interpreter sees the cancel when the call into the child returns. In the examples, a loop waits until the script runs, and the examples run with `--allow thread --allow event`.
        }
        returns {An empty string.}
        flags {--allow event}
        see {{thread send} {interp cancel}}
        argument ID {
            type {thread id}
            summary {The thread to stop.}
        }
        argument RESULT {
            type string
            optional
            default {eval canceled}
            summary {The message of the error.}
        }
        example {
            set t [thread::create]
            thread::send -async $t {tsv::set s go 1; while 1 {}} r
            while {![tsv::exists s go]} {}
            thread::cancel $t
            vwait r
            set r
        } {eval canceled}
        example {
            set t [thread::create]
            thread::send -async $t {tsv::set s go2 1; while 1 {}} r
            while {![tsv::exists s go2]} {}
            thread::cancel $t stopped
            vwait r
            set r
        } stopped
        example {
            set t [thread::create]
            thread::cancel $t
            thread::send $t {expr 4}
        } 4 -note {A thread that runs no script does not change.}
        error {thread::cancel} {wrong # args: should be "thread::cancel ?-unwind? id ?result?"} {TCL WRONGARGS}
        error {thread::cancel [thread::id]} {the main thread cannot be canceled} NONE
        error {thread::cancel tid0x99} {thread "tid0x99" does not exist} NONE
        option -unwind {
            type flag
            summary {Gives an error that catch cannot stop, and ends the thread.}
            description {The error `eval unwound` goes through each `catch` of the script, and also ends the `thread::wait` of the thread, so the thread ends, also when it runs no script. The error goes to the proc of `thread::errorproc` or to the output.}
            example {
                proc ep {id info} {}
                thread::errorproc ep
                set t [thread::create -joinable]
                thread::send -async $t {tsv::set s go3 1; catch {while 1 {}}} r
                while {![tsv::exists s go3]} {}
                thread::cancel -unwind $t
                thread::join $t
            } 1
            error {thread::cancel -unwind} {wrong # args: should be "thread::cancel ?-unwind? id ?result?"} {TCL WRONGARGS}
        }
    }

    subcommand unwind {
        synopsis {thread::unwind}
        summary {Ends the wait of the calling thread.}
        description {The command `thread::unwind` is `thread::release` for the calling thread: at the count 0 the `thread::wait` of the thread returns. In the main thread it has no effect.}
        returns {An empty string.}
        see {{thread wait} {thread release}}
        example {
            set t [thread::create -joinable]
            thread::send $t thread::unwind
            thread::join $t
        } 0
        example {thread::unwind} {}
        error {thread::unwind x} {wrong # args: should be "thread::unwind"} {TCL WRONGARGS}
    }

    subcommand exit {
        synopsis {thread::exit ?STATUS?}
        summary {Ends the calling thread.}
        description {
            The command `thread::exit` ends the calling thread at once, with STATUS as its exit status for `thread::join`. The default status is 666. A `catch` cannot stop it. A `thread::send` that waits for the script that calls it gets the error `thread::exit` with the code `THREAD STOPPED`. The main thread cannot end with `thread::exit`: use `exit`.
        }
        returns {The command does not return.}
        see {{thread join} exit}
        argument STATUS {
            type integer
            optional
            default 666
            summary {The exit status.}
        }
        example {
            set t [thread::create -joinable {thread::exit 3}]
            thread::join $t
        } 3
        example {
            set t [thread::create -joinable {thread::exit}]
            thread::join $t
        } 666
        error {thread::exit} {the main thread cannot exit with thread::exit} NONE
        error {thread::exit a b} {wrong # args: should be "thread::exit ?status?"} {TCL WRONGARGS}
    }

    subcommand configure {
        synopsis {thread::configure ID}
        synopsis {thread::configure ID OPTION}
        synopsis {thread::configure ID OPTION VALUE ?OPTION VALUE ...?}
        summary {Reads or sets the options of a thread.}
        description {
            The command `thread::configure` gives the options of the thread ID and their values as a list, gives the value of one OPTION, or sets one or more options. A set parses each value first, so an error leaves the thread as it was.
        }
        returns {A list of options and values, one value, or an empty string for a set.}
        see {{thread send}}
        argument ID {
            type {thread id}
            summary {The thread.}
        }
        example {
            set t [thread::create]
            thread::configure $t
        } {-eventmark 0 -unwindonerror 0 -errorstate 0}
        example {
            set t [thread::create]
            thread::configure $t -eventmark 2 -unwindonerror 1
            thread::configure $t
        } {-eventmark 2 -unwindonerror 1 -errorstate 0}
        error {thread::configure} {wrong # args: should be "thread::configure threadlId ?optionName? ?value? ?optionName value?..."} {TCL WRONGARGS}
        error {thread::configure [thread::id] -bogus} {bad option "-bogus", should be one of -eventmark, -unwindonerror or -errorstate} NONE
        error {thread::configure tid0x99} {thread "tid0x99" does not exist} NONE
        option -eventmark {
            value N
            type {integer, 0 or more}
            default 0
            summary {Makes an asynchronous send wait while the queue of the thread has N messages.}
            description {With N above 0, a `thread::send -async` to the thread waits while its queue has N messages. With 0, the queue has no such bound, up to `max_queue` of the group.}
            example {
                set t [thread::create]
                thread::configure $t -eventmark 5
                thread::configure $t -eventmark
            } 5
            error {thread::configure [thread::id] -eventmark -1} {expected a count but got "-1"} NONE
            error {thread::configure [thread::id] -eventmark x} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -unwindonerror {
            value BOOLEAN
            type boolean
            default 0
            summary {Ends the thread after a sent script with an error.}
            description {With a true value, the thread ends after a script of `thread::send` gives an error.}
            example {
                set t [thread::create]
                thread::configure $t -unwindonerror yes
                thread::configure $t -unwindonerror
            } 1
            error {thread::configure [thread::id] -unwindonerror maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        option -errorstate {
            value BOOLEAN
            type boolean
            default 0
            summary {Accepted for the Thread package, and always 0.}
            description {A set of `-errorstate` checks the value and has no other effect, and a read gives 0.}
            example {
                thread::configure [thread::id] -errorstate 1
                thread::configure [thread::id] -errorstate
            } 0
            error {thread::configure [thread::id] -errorstate maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
    }

    subcommand errorproc {
        synopsis {thread::errorproc ?PROC?}
        summary {Sets or gives the proc that gets the errors of the threads.}
        description {
            With PROC, the command `thread::errorproc` sets the proc that gets each error of a thread that no sender gets: an error of the script of `thread::create`, and of a script of `thread::send -async` with no variable. The proc runs in the thread that set it, in its event loop, with two arguments: the id of the thread and the error info. An empty PROC removes the proc, and the errors go to the output again. With no argument, the command gives the name of the proc.

            The examples of this page run with `--allow thread --allow event`.
        }
        returns {An empty string, or the name of the proc.}
        flags {--allow event}
        see {{thread send} {interp bgerror}}
        argument PROC {
            type {command name}
            optional
            summary {The proc of the errors, or an empty string.}
        }
        example {thread::errorproc} {}
        example {
            proc ep {id info} {set ::got [lindex [split $info \n] 0]}
            thread::errorproc ep
            set t [thread::create]
            thread::send -async $t {error oops}
            vwait ::got
            set ::got
        } oops
        example {
            thread::errorproc ep
            thread::errorproc {}
            thread::errorproc
        } {}
        error {thread::errorproc a b} {wrong # args: should be "thread::errorproc ?proc?"} {TCL WRONGARGS}
    }

    subcommand transfer {
        synopsis {thread::transfer ID CHANNEL}
        summary {Moves a channel to another thread.}
        description {
            The command `thread::transfer` moves CHANNEL from the calling thread to the thread ID. The channel keeps its name, and it is gone from the calling thread. A file and a socket move. A server socket, a command pipeline, and a channel that the interpreter shares, such as `stdout`, stay. The move removes the `fileevent` handlers of the channel. Between a parent and a thread of the level `process`, the descriptor and its buffered input move.

            The commands of the channels need the capability channels, as each channel does, and exist on Linux, macOS, and Windows. The examples of this page run with `--allow thread --allow channels,file`.
        }
        returns {An empty string.}
        flags {--allow channels,file}
        see {{thread detach} {thread attach} open}
        argument ID {
            type {thread id}
            summary {The thread that gets the channel.}
        }
        argument CHANNEL {
            type {channel name}
            summary {A channel of the calling thread.}
        }
        example {
            set t [thread::create]
            set f [open note.txt w]
            thread::transfer $t $f
            thread::send $t [list puts $f hello]
            thread::send $t [list close $f]
            set g [open note.txt]
            set line [gets $g]
            close $g
            set line
        } hello
        error {thread::transfer} {wrong # args: should be "thread::transfer id channel"} {TCL WRONGARGS}
        error {thread::transfer [thread::create] nochan} {can not find channel named "nochan"} NONE
        error {thread::transfer [thread::create] stdout} {channel is shared} NONE
        error {thread::transfer tid0x99 stdout} {thread "tid0x99" does not exist} NONE
    }

    subcommand detach {
        synopsis {thread::detach CHANNEL}
        summary {Removes a channel from the calling thread for an attach in another thread.}
        description {The command `thread::detach` is the first half of `thread::transfer`: it removes CHANNEL from the calling thread, and a later `thread::attach` in a thread of the group puts it in that thread. A detached channel that no thread attaches closes at the end of the group. The examples of this page run with `--allow thread --allow channels,file`.}
        returns {An empty string.}
        flags {--allow channels,file}
        see {{thread attach} {thread transfer}}
        argument CHANNEL {
            type {channel name}
            summary {A channel of the calling thread.}
        }
        example {
            set f [open note.txt w]
            puts $f hello
            close $f
            set f [open note.txt]
            thread::detach $f
            set t [thread::create]
            thread::send $t [list thread::attach $f]
            thread::send $t [list gets $f]
        } hello
        error {thread::detach} {wrong # args: should be "thread::detach channel"} {TCL WRONGARGS}
        error {thread::detach nochan} {can not find channel named "nochan"} NONE
    }

    subcommand attach {
        synopsis {thread::attach CHANNEL}
        summary {Puts a detached channel in the calling thread.}
        description {The command `thread::attach` is the second half of `thread::transfer`: it puts CHANNEL, which a `thread::detach` took out of a thread of the group, in the calling thread with the same name. The examples of this page run with `--allow thread --allow channels,file`.}
        returns {An empty string.}
        flags {--allow channels,file}
        see {{thread detach} {thread transfer}}
        argument CHANNEL {
            type {channel name}
            summary {A detached channel.}
        }
        example {
            set f [open note.txt w]
            thread::detach $f
            thread::attach $f
            puts -nonewline $f hi
            close $f
            file size note.txt
        } 2
        error {thread::attach} {wrong # args: should be "thread::attach channel"} {TCL WRONGARGS}
        error {thread::attach nochan} {channel not detached} NONE
    }

    subcommand mutex {
        synopsis {thread::mutex create ?-recursive?}
        synopsis {thread::mutex lock MUTEX}
        synopsis {thread::mutex unlock MUTEX}
        synopsis {thread::mutex destroy MUTEX}
        summary {Makes, locks, unlocks, and removes the mutexes of the group.}
        description {
            The command `thread::mutex` works on the mutexes of the group. `create` makes a mutex and gives its handle, such as `mid0`. `lock` waits until the calling thread holds the mutex, `unlock` unlocks it, and `destroy` removes it. A handle is a name in a table of the group, so a bad name is an error.

            An exclusive mutex gives an error when the thread that holds it locks it again. A recursive mutex counts the locks of its thread, and each lock needs its unlock. A lock waits in slices of 50 ms and checks the stop flag of the thread after each one, so a cancel stops a thread that waits. A mutex that a thread holds at its end goes free. A `destroy` of a mutex that a thread holds is an error.

            The handles of `thread::mutex`, `thread::rwmutex`, and `thread::cond` come from one counter of the group.
        }
        returns {The handle for `create`, else an empty string.}
        see {{thread rwmutex} {thread cond} {thread eval} {tsv lock}}
        argument MUTEX {
            type {mutex handle}
            summary {A handle of `thread::mutex create`.}
        }
        example {thread::mutex create} mid0
        example {
            set m [thread::mutex create]
            thread::mutex lock $m
            thread::mutex unlock $m
            thread::mutex destroy $m
        } {}
        error {thread::mutex} {wrong # args: should be "thread::mutex option ?args?"} {TCL WRONGARGS}
        error {thread::mutex bogus x} {bad option "bogus": must be create, destroy, lock, or unlock} NONE
        error {thread::mutex lock mid99} {no such mutex "mid99"} NONE
        error {
            set m [thread::mutex create]
            thread::mutex lock $m
            thread::mutex lock $m
        } {locking the same exclusive mutex twice from the same thread} NONE
        error {
            set m [thread::mutex create]
            thread::mutex unlock $m
        } {mutex is not locked} NONE
        error {
            set m [thread::mutex create]
            set t [thread::create]
            thread::send $t [list thread::mutex lock $m]
            thread::mutex destroy $m
        } {mutex is in use} NONE
        option -recursive {
            type flag
            summary {Makes a mutex that its thread can lock more than once.}
            description {The mutex counts the locks of the thread that holds it, and goes free after the same count of unlocks.}
            example {
                set m [thread::mutex create -recursive]
                thread::mutex lock $m
                thread::mutex lock $m
                thread::mutex unlock $m
                thread::mutex unlock $m
            } {}
            error {thread::mutex create -bogus} {wrong # args: should be "thread::mutex create ?-recursive?"} {TCL WRONGARGS}
        }
    }

    subcommand rwmutex {
        synopsis {thread::rwmutex create}
        synopsis {thread::rwmutex rlock MUTEX}
        synopsis {thread::rwmutex wlock MUTEX}
        synopsis {thread::rwmutex unlock MUTEX}
        synopsis {thread::rwmutex destroy MUTEX}
        summary {Makes and locks the read and write mutexes of the group.}
        description {
            The command `thread::rwmutex` works on mutexes with two kinds of lock. `create` makes one and gives its handle, such as `wid0`. `rlock` gets a read lock, which many threads can hold at one time, and which a thread can get more than once. `wlock` gets the write lock, which one thread holds with no reader. `unlock` releases one lock, and `destroy` removes the mutex.

            A thread that holds a read lock or the write lock and asks for the write lock gets an error. The waits work as for `thread::mutex`.
        }
        returns {The handle for `create`, else an empty string.}
        see {{thread mutex} {thread cond}}
        argument MUTEX {
            type {mutex handle}
            summary {A handle of `thread::rwmutex create`.}
        }
        example {thread::rwmutex create} wid0
        example {
            set w [thread::rwmutex create]
            thread::rwmutex rlock $w
            thread::rwmutex rlock $w
            thread::rwmutex unlock $w
            thread::rwmutex unlock $w
        } {}
        example {
            set w [thread::rwmutex create]
            thread::rwmutex wlock $w
            thread::rwmutex unlock $w
            thread::rwmutex destroy $w
        } {}
        error {thread::rwmutex} {wrong # args: should be "thread::rwmutex option ?args?"} {TCL WRONGARGS}
        error {thread::rwmutex rlock} {wrong # args: should be "thread::rwmutex rlock mutexHandle"} {TCL WRONGARGS}
        error {thread::rwmutex rlock x} {no such mutex "x"} NONE
        error {
            set w [thread::rwmutex create]
            thread::rwmutex wlock $w
            thread::rwmutex wlock $w
        } {write-locking the same read-write mutex twice from the same thread} NONE
        error {
            set w [thread::rwmutex create]
            thread::rwmutex rlock $w
            thread::rwmutex wlock $w
        } {write-locking a read-locked mutex} NONE
    }

    subcommand cond {
        synopsis {thread::cond create}
        synopsis {thread::cond wait COND MUTEX ?MS?}
        synopsis {thread::cond notify COND}
        synopsis {thread::cond destroy COND}
        summary {Makes and uses the condition variables of the group.}
        description {
            The command `thread::cond` works on condition variables. `create` makes one and gives its handle, such as `cid0`. `wait` unlocks MUTEX, waits for a `notify` of COND or for MS milliseconds, and locks MUTEX again before it returns. The calling thread must hold MUTEX, an exclusive mutex of `thread::mutex`. `notify` wakes each thread that waits on COND. `destroy` removes it, and a `destroy` of a condition that a thread waits on is an error.

            A wait can end with no notify, so test the state that the wait is for in a loop. A wait waits in slices of 50 ms and checks the stop flag of the thread after each one.
        }
        returns {The handle for `create`, else an empty string.}
        see {{thread mutex}}
        argument COND {
            type {condition handle}
            summary {A handle of `thread::cond create`.}
        }
        argument MUTEX {
            type {mutex handle}
            summary {An exclusive mutex that the calling thread holds.}
        }
        argument MS {
            type {integer, milliseconds}
            optional
            summary {The longest wait, or none for a wait that only a notify ends.}
        }
        example {thread::cond create} cid0
        example {
            set c [thread::cond create]
            set m [thread::mutex create]
            thread::mutex lock $m
            thread::cond wait $c $m 10
            thread::mutex unlock $m
        } {} -note {No thread notifies, so the wait ends after 10 ms.}
        example {
            set c [thread::cond create]
            thread::cond notify $c
            thread::cond destroy $c
        } {}
        error {thread::cond} {wrong # args: should be "thread::cond option ?args?"} {TCL WRONGARGS}
        error {thread::cond bogus x} {bad option "bogus": must be create, destroy, notify, or wait} NONE
        error {thread::cond wait cid99 mid99} {no such condition variable "cid99"} NONE
        error {
            set c [thread::cond create]
            set m [thread::mutex create]
            thread::cond wait $c $m 10
        } {mutex not locked or wrong type} NONE
        error {thread::cond wait x} {wrong # args: should be "thread::cond wait condHandle mutexHandle ?timeout?"} {TCL WRONGARGS}
    }

    subcommand eval {
        synopsis {thread::eval ?-lock MUTEX? ARG ?ARG ...?}
        summary {Runs a script while the calling thread holds a mutex.}
        description {The command `thread::eval` locks MUTEX, or a mutex of the group with no `-lock`, runs the script, and unlocks the mutex, also after an error. Two or more ARG words are joined with spaces into one script, as `eval` does.}
        returns {The result of the script.}
        see {{thread mutex} {tsv lock} eval}
        argument ARG {
            type script
            repeats
            summary {The script, or words that form it.}
        }
        example {thread::eval {expr {6 * 7}}} 42
        example {
            set m [thread::mutex create]
            thread::eval -lock $m {set z 1}
        } 1
        example {thread::eval set zz 2} 2
        error {thread::eval} {wrong # args: should be "thread::eval ?-lock <mutexHandle>? arg ?arg...?"} {TCL WRONGARGS}
        error {thread::eval {error inside}} inside NONE
        option -lock {
            value MUTEX
            type {mutex handle}
            summary {Holds this mutex in place of the mutex of the group.}
            description {MUTEX is a handle of `thread::mutex create`. The calling thread must not hold an exclusive MUTEX already.}
            example {
                set m [thread::mutex create]
                thread::eval -lock $m set q 3
            } 3
            error {thread::eval -lock mid99 {expr 1}} {no such mutex "mid99"} NONE
            error {
                set m [thread::mutex create]
                thread::mutex lock $m
                thread::eval -lock $m {expr 1}
            } {locking the same exclusive mutex twice from the same thread} NONE
        }
    }
}
