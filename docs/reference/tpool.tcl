# The command reference: tpool. The format is in
# docs/dev/reference-format.md.

command tpool {
    area threads
    since 1.0.0-beta.1
    capability thread
    flags {--allow thread}
    synopsis {tpool::COMMAND ?ARG ...?}
    summary {Thread pools: a group of worker threads that run jobs and keep their results.}
    description {
        The commands of `tpool` make pools of worker threads. `tpool::post` gives a pool a job, a script, and gives a job id. A worker runs the job, and `tpool::wait` and `tpool::get` give the result. A worker is a thread of the group with its own interpreter. It runs `-initcmd` one time and then keeps its interpreter between jobs, so a proc of `-initcmd` compiles one time for each worker.

        Each command is a command of its own in the namespace `tpool`, such as `tpool::post`. There is no ensemble `tpool`: this reference gives each command a page under `tpool`. The commands exist only with the capability `thread`. The `ztcl` program flag is `--allow thread`.

        A pool id has the form `tpool0x` and a counter, such as `tpool0x1`, and a job id is an integer from 1. A script and a result cross as copies that keep their kinds. The workers count in `max_threads` of the group, and they are not in the list of `thread::names`. A pool id with no pool gives `can not find threadpool "ID"` with `-errorcode NONE`.

        A pool lives until its reference count goes to 0 with `tpool::release`. Then it leaves the table at once, and its workers end after their jobs. The examples release each pool, so the workers do not wait in the group.
    }
    returns {The result of the command.}
    names {tpool::cancel tpool::create tpool::get tpool::names tpool::post tpool::preserve tpool::release tpool::resume tpool::suspend tpool::wait}
    see {thread tsv}
    difference {A pool keeps a result until `tpool::get` reads it, and the read frees it, so a second `tpool::get` of a job gives `no such job`.}
    example {
        set p [tpool::create -initcmd {proc sq x {expr {$x * $x}}}]
        set j [tpool::post $p {sq 7}]
        tpool::wait $p $j
        set r [tpool::get $p $j]
        tpool::release $p
        set r
    } 49
    example {
        set p [tpool::create -maxworkers 2]
        set jobs {}
        foreach n {1 2 3} { lappend jobs [tpool::post $p "expr {$n * 10}"] }
        set r {}
        foreach j $jobs {
            tpool::wait $p $j
            lappend r [tpool::get $p $j]
        }
        tpool::release $p
        set r
    } {10 20 30}
    error {tpool::post nopool {expr 1}} {can not find threadpool "nopool"} NONE

    subcommand create {
        synopsis {tpool::create ?-minworkers N? ?-maxworkers N? ?-idletime SECONDS? ?-initcmd SCRIPT? ?-exitcmd SCRIPT?}
        summary {Makes a new thread pool and gives its id.}
        description {
            The command `tpool::create` makes a pool and starts `-minworkers` workers. Each of those first workers runs `-initcmd` before the command returns, so an error of `-initcmd` is the error of `tpool::create`. A later worker starts at a post when no worker is idle and the pool has fewer than `-maxworkers` workers.

            Each option has a value, and an unknown option, or an option with no value, gives the usage of the command. The new pool has the reference count 0.
        }
        returns {The id of the new pool, such as `tpool0x1`.}
        see {{tpool post} {tpool release}}
        example {
            set p [tpool::create]
            tpool::release $p
            set p
        } tpool0x1
        error {tpool::create -bogus 1} {wrong # args: should be "tpool::create ?-minworkers count? ?-maxworkers count? ?-initcmd script? ?-exitcmd script? ?-idletime seconds?"} {TCL WRONGARGS}
        error {tpool::create -minworkers} {wrong # args: should be "tpool::create ?-minworkers count? ?-maxworkers count? ?-initcmd script? ?-exitcmd script? ?-idletime seconds?"} {TCL WRONGARGS}
        option -minworkers {
            value N
            type integer
            default 0
            summary {Gives the count of workers that start with the pool and stay.}
            description {The pool starts N workers at once, and an idle worker does not end below N workers. A value below 0 counts as 0, and a value above `-maxworkers` raises `-maxworkers` to N.}
            example {
                set p [tpool::create -minworkers 2 -initcmd {tsv::incr w n}]
                set r [tsv::get w n]
                tpool::release $p
                set r
            } 2 -note {Each worker ran -initcmd before the create returned.}
            error {tpool::create -minworkers x} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -maxworkers {
            value N
            type integer
            default 4
            summary {Gives the largest count of workers of the pool.}
            description {The pool starts no more than N workers. A value below 1 counts as 1. With all the workers busy, a post waits in the queue of the pool for a free worker.}
            example {
                set p [tpool::create -maxworkers 1]
                set jobs {}
                foreach n {1 2 3} { lappend jobs [tpool::post $p "expr {$n * 10}"] }
                set r {}
                foreach j $jobs {
                    tpool::wait $p $j
                    lappend r [tpool::get $p $j]
                }
                tpool::release $p
                set r
            } {10 20 30} -note {One worker runs the three jobs one after the other.}
            error {tpool::create -maxworkers x} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -idletime {
            value SECONDS
            type integer
            default 0
            summary {Ends a worker that has no job for this many seconds.}
            description {A worker with no job for SECONDS seconds ends, down to `-minworkers` workers, and runs `-exitcmd` before its end. With 0 the workers do not end for want of a job.}
            example {
                set p [tpool::create -idletime 1 -exitcmd {tsv::set ex done 1}]
                tpool::wait $p [tpool::post $p {expr 1}]
                while {![tsv::exists ex done]} {}
                tpool::release $p
                tsv::get ex done
            } 1 -note {The loop ends when the idle worker ends, about one second after its job.}
            error {tpool::create -idletime x} {expected integer but got "x"} {TCL VALUE NUMBER}
        }
        option -initcmd {
            value SCRIPT
            type script
            summary {Gives the script that each worker runs one time at its start.}
            description {Each worker runs SCRIPT at its start, before its first job, and keeps the procs and the variables that it makes for each later job. An error of SCRIPT in a worker of `-minworkers` is the error of `tpool::create`.}
            example {
                set p [tpool::create -initcmd {set ::base 10}]
                set j [tpool::post $p {incr ::base}]
                tpool::wait $p $j
                set r [tpool::get $p $j]
                tpool::release $p
                set r
            } 11
            error {tpool::create -minworkers 1 -initcmd {error boom}} boom NONE
        }
        option -exitcmd {
            value SCRIPT
            type script
            summary {Gives the script that each worker runs before its end.}
            description {A worker runs SCRIPT before it ends: after an idle time, or after the release of the pool. A worker that a stop ends does not run it.}
            example {
                set p [tpool::create -minworkers 1 -exitcmd {tsv::set ex done 1}]
                tpool::release $p
                while {![tsv::exists ex done]} {}
                tsv::get ex done
            } 1
            noerrors {Each text is a valid SCRIPT for the create. An error of SCRIPT in the worker has no caller.}
        }
    }

    subcommand post {
        synopsis {tpool::post ?-detached? ?-nowait? POOL SCRIPT}
        summary {Gives a job to a pool and gives its job id.}
        description {
            The command `tpool::post` puts SCRIPT in the queue of the pool and gives the id of the new job. A worker runs it at the global level of its interpreter. When no worker is idle and the pool has fewer than `-maxworkers` workers, the post starts one. A post that needs a worker when the group has no free thread waits for a free worker of the pool, and with no worker at all it gives the error of the limit.
        }
        returns {The job id, or an empty string with `-detached`.}
        see {{tpool wait} {tpool get} {tpool cancel}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        argument SCRIPT {
            type script
            summary {The job.}
        }
        example {
            set p [tpool::create]
            set j [tpool::post $p {expr 1}]
            tpool::release $p
            set j
        } 1
        error {tpool::post} {wrong # args: should be "tpool::post ?-detached? ?-nowait? tpoolId script"} {TCL WRONGARGS}
        error {tpool::post -bogus p x} {wrong # args: should be "tpool::post ?-detached? ?-nowait? tpoolId script"} {TCL WRONGARGS}
        error {tpool::post nopool x} {can not find threadpool "nopool"} NONE
        option -detached {
            type flag
            summary {Keeps no result of the job.}
            description {The pool forgets the job when it ends, so the post gives an empty string, and `tpool::wait` and `tpool::get` cannot name the job. Use it for a job whose effect is all that counts, such as a write to `tsv`.}
            example {
                set p [tpool::create]
                tpool::post -detached $p {tsv::set d k 1}
                while {![tsv::exists d k]} {}
                tpool::release $p
                tsv::get d k
            } 1
            noerrors {A flag has no value to check.}
        }
        option -nowait {
            type flag
            summary {Queues the job and starts no worker when the pool has one.}
            description {The job waits in the queue for a worker of the pool. A pool with no worker still starts one.}
            example {
                set p [tpool::create]
                set j [tpool::post -nowait $p {expr 2}]
                tpool::wait $p $j
                set r [tpool::get $p $j]
                tpool::release $p
                set r
            } 2
            noerrors {A flag has no value to check.}
        }
    }

    subcommand wait {
        synopsis {tpool::wait POOL JOBS ?VARNAME?}
        summary {Waits until a job of a list ends, and gives the jobs that ended.}
        description {
            The command `tpool::wait` waits until one job or more of the list JOBS ends, and gives the ids of the jobs of the list that ended. With VARNAME, the variable gets the ids of the jobs of the list that did not end. An id that names no job of the pool is left out of both lists, so a list with no known job gives an empty list at once. While it waits, the caller runs the scripts that other threads send to it.

            A wait on a suspended pool where no job of the list runs or ended gives an error, so the wait has an end.
        }
        returns {A list of job ids.}
        see {{tpool post} {tpool get}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        argument JOBS {
            type {list of job ids}
            summary {The jobs to wait for.}
        }
        argument VARNAME {
            type {variable name}
            optional
            summary {The variable for the jobs that did not end.}
        }
        example {
            set p [tpool::create]
            set j [tpool::post $p {expr 1}]
            set r [tpool::wait $p $j]
            tpool::release $p
            set r
        } 1
        example {
            set p [tpool::create]
            set jobs {}
            foreach n {1 2 3} { lappend jobs [tpool::post $p "expr $n"] }
            set done {}
            while {[llength $jobs]} {
                lappend done {*}[tpool::wait $p $jobs jobs]
            }
            tpool::release $p
            lsort -integer $done
        } {1 2 3} -note {Each turn of the loop waits for the jobs that did not end.}
        example {
            set p [tpool::create]
            set r [tpool::wait $p 999]
            tpool::release $p
            set r
        } {}
        error {tpool::wait} {wrong # args: should be "tpool::wait tpoolId jobIdList ?listVar"} {TCL WRONGARGS}
        error {tpool::wait nopool 1} {can not find threadpool "nopool"} NONE
        error {
            set p [tpool::create]
            tpool::suspend $p
            tpool::wait $p [tpool::post $p {expr 1}]
        } {the jobs of a suspended pool cannot end} NONE
        error {
            set p [tpool::create]
            tpool::wait $p {a b}
        } {expected integer but got "a"} {TCL VALUE NUMBER}
    }

    subcommand get {
        synopsis {tpool::get POOL JOB ?VARNAME?}
        summary {Gives the result of a job that ended, and forgets the job.}
        description {
            The command `tpool::get` gives the result of the job JOB, which must have ended. An error of the job is the error of `tpool::get`, with its message and its `-errorcode`. With VARNAME, the result or the message goes to the variable, and the command gives the return code of the job: 0 for a result, 1 for an error, and 3 for `break`. The pool then forgets the job, so a second `tpool::get` of it is an error.
        }
        returns {The result of the job, or its return code with VARNAME.}
        see {{tpool wait} {tpool post}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        argument JOB {
            type {job id}
            summary {A job that ended.}
        }
        argument VARNAME {
            type {variable name}
            optional
            summary {The variable for the result.}
        }
        example {
            set p [tpool::create]
            set j [tpool::post $p {expr {6 * 7}}]
            tpool::wait $p $j
            set r [tpool::get $p $j]
            tpool::release $p
            set r
        } 42
        example {
            set p [tpool::create]
            set j [tpool::post $p {error bad}]
            tpool::wait $p $j
            set r [list [tpool::get $p $j m] $m]
            tpool::release $p
            set r
        } {1 bad}
        example {
            set p [tpool::create]
            set j [tpool::post $p {error bad {} {MY CODE}}]
            tpool::wait $p $j
            catch {tpool::get $p $j} m o
            tpool::release $p
            list $m [dict get $o -errorcode]
        } {bad {MY CODE}}
        error {tpool::get} {wrong # args: should be "tpool::get tpoolId jobId ?result?"} {TCL WRONGARGS}
        error {tpool::get nopool 1} {can not find threadpool "nopool"} NONE
        error {
            set p [tpool::create]
            tpool::get $p 999
        } {no such job} NONE
        error {
            set p [tpool::create]
            tpool::suspend $p
            tpool::get $p [tpool::post $p {expr 1}]
        } {job not completed} NONE
        error {
            set p [tpool::create]
            tpool::get $p abc
        } {expected integer but got "abc"} {TCL VALUE NUMBER}
    }

    subcommand cancel {
        synopsis {tpool::cancel POOL JOBS ?VARNAME?}
        summary {Removes jobs of a pool that did not start.}
        description {The command `tpool::cancel` removes each job of the list JOBS that waits in the queue and did not start, and gives the ids of the removed jobs. With VARNAME, the variable gets the ids of the jobs of the list that run or ended, which stay. An id that names no job is left out of both lists.}
        returns {A list of the removed job ids.}
        see {{tpool post} {tpool suspend}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        argument JOBS {
            type {list of job ids}
            summary {The jobs to remove.}
        }
        argument VARNAME {
            type {variable name}
            optional
            summary {The variable for the jobs that stay.}
        }
        example {
            set p [tpool::create]
            tpool::suspend $p
            set j [tpool::post $p {expr 1}]
            set r [tpool::cancel $p $j]
            tpool::release $p
            set r
        } 1 -note {The suspended pool starts no job, so the job is still in the queue.}
        example {
            set p [tpool::create]
            set j [tpool::post $p {expr 1}]
            tpool::wait $p $j
            set r [list [tpool::cancel $p $j left] $left]
            tpool::release $p
            set r
        } {{} 1} -note {The job ended, so it stays.}
        error {tpool::cancel} {wrong # args: should be "tpool::cancel tpoolId jobIdList ?listVar"} {TCL WRONGARGS}
        error {tpool::cancel nopool 1} {can not find threadpool "nopool"} NONE
    }

    subcommand suspend {
        synopsis {tpool::suspend POOL}
        summary {Stops the start of new jobs of a pool.}
        description {The command `tpool::suspend` stops the workers of the pool from taking jobs out of the queue. A job that runs goes on to its end. A post still queues its job, and `tpool::resume` starts the jobs again.}
        returns {An empty string.}
        see {{tpool resume} {tpool cancel}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        example {
            set p [tpool::create]
            tpool::suspend $p
            set j [tpool::post $p {expr 1}]
            catch {tpool::get $p $j} m
            tpool::release $p
            set m
        } {job not completed}
        error {tpool::suspend} {wrong # args: should be "tpool::suspend tpoolId"} {TCL WRONGARGS}
        error {tpool::suspend nopool} {can not find threadpool "nopool"} NONE
    }

    subcommand resume {
        synopsis {tpool::resume POOL}
        summary {Starts the jobs of a suspended pool again.}
        description {The command `tpool::resume` lets the workers of the pool take jobs out of the queue again, after `tpool::suspend`. On a pool that is not suspended it has no effect.}
        returns {An empty string.}
        see {{tpool suspend}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        example {
            set p [tpool::create]
            tpool::suspend $p
            set j [tpool::post $p {expr 5}]
            tpool::resume $p
            tpool::wait $p $j
            set r [tpool::get $p $j]
            tpool::release $p
            set r
        } 5
        error {tpool::resume} {wrong # args: should be "tpool::resume tpoolId"} {TCL WRONGARGS}
        error {tpool::resume nopool} {can not find threadpool "nopool"} NONE
    }

    subcommand preserve {
        synopsis {tpool::preserve POOL}
        summary {Adds one to the reference count of a pool.}
        description {The command `tpool::preserve` adds one to the reference count of the pool and gives the new count. A new pool has the count 0. Each `tpool::release` subtracts one, and the release that leaves 0 ends the pool.}
        returns {The new reference count.}
        see {{tpool release}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        example {
            set p [tpool::create]
            set r [list [tpool::preserve $p] [tpool::preserve $p]]
            tpool::release $p
            tpool::release $p
            set r
        } {1 2}
        error {tpool::preserve} {wrong # args: should be "tpool::preserve tpoolId"} {TCL WRONGARGS}
        error {tpool::preserve nopool} {can not find threadpool "nopool"} NONE
    }

    subcommand release {
        synopsis {tpool::release POOL}
        summary {Subtracts one from the reference count of a pool, and ends the pool at 0.}
        description {
            The command `tpool::release` subtracts one from the reference count of the pool and gives the new count. The count does not go below 0. When the count is 0 after the release, the pool leaves the table at once, so its id names no pool, and its workers end after their jobs. A release of a new pool, with the count 0, ends it.
        }
        returns {The new reference count.}
        see {{tpool preserve} {tpool names}}
        argument POOL {
            type {pool id}
            summary {The pool.}
        }
        example {
            set p [tpool::create]
            tpool::preserve $p
            tpool::preserve $p
            set r [tpool::release $p]
            tpool::release $p
            set r
        } 1
        example {
            set p [tpool::create]
            tpool::release $p
            tpool::names
        } {}
        error {tpool::release} {wrong # args: should be "tpool::release tpoolId"} {TCL WRONGARGS}
        error {
            set p [tpool::create]
            tpool::release $p
            tpool::release $p
        } {can not find threadpool "tpool0x3"} NONE
    }

    subcommand names {
        synopsis {tpool::names}
        summary {Gives the ids of the pools of the group.}
        description {The command `tpool::names` gives the id of each pool of the group, in the order of their creation. A released pool is not in the list.}
        returns {A list of pool ids.}
        see {{tpool create}}
        example {tpool::names} {}
        example {
            set a [tpool::create]
            set b [tpool::create]
            set r [tpool::names]
            tpool::release $a
            tpool::release $b
            set r
        } {tpool0x1 tpool0x2}
        error {tpool::names x} {wrong # args: should be "tpool::names"} {TCL WRONGARGS}
    }
}
