# The command reference: ztcl::service. The format is in
# docs/dev/reference-format.md.

command ztcl::service {
    area ztcl
    since 1.0.0-beta.30
    capability service
    flags {--allow service}
    synopsis {ztcl::service SUBCOMMAND ?ARG ...?}
    summary {Reports to systemd that a service is ready and alive.}
    description {
        Sends messages to the service manager of the process, and gives the time in which the manager wants a sign of life. The manager is systemd on Linux. With no manager, and on other systems, both subcommands give 0.

        The command is not a package: it exists when the embedder turns on the capability `service`, and a child interp has it only when its parent has it. The host reads the variables `NOTIFY_SOCKET`, `WATCHDOG_USEC`, and `WATCHDOG_PID` of its environment. The script gives no path and sees none, so the capability opens this one socket only.

        The examples of this page run with `--allow service` and with no service manager.
    }
    example {
        ztcl::service notify READY=1
    } 0
    page modules/service/
    see {after vwait socket}
    error {ztcl::service} {wrong # args: should be "ztcl::service subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::service stop} {unknown or ambiguous subcommand "stop": must be notify or watchdog} NONE
    subcommand notify {
        synopsis {ztcl::service notify NAME=VALUE ?NAME=VALUE ...?}
        summary {Sends a message to the service manager.}
        description {
            Sends one datagram with the assignments, one for each line, to the socket of `NOTIFY_SOCKET`. A path from the root and an abstract name that starts with `@` work. The assignments are those of `sd_notify(3)`: `READY=1` when the service is ready, `STATUS=TEXT` for one line of text in `systemctl status`, `WATCHDOG=1` as a sign of life, and `STOPPING=1` at the start of the end.

            The name of an assignment has letters, digits, and `_`. A value with a newline or a NUL byte is an error, and so is a message of more than 4,096 bytes, which is the most that systemd reads. These checks come first, also with no service manager.

            A socket that does not exist or refuses the message, and a queue that is full for a second, give the code `ZTCL SERVICE FAILED`.
        }
        returns {1 when the message was sent, or 0 with no `NOTIFY_SOCKET`.}
        example {
            catch {ztcl::service notify "STATUS=one\nMAINPID=1"} msg opts
            list $msg [dict get $opts -errorcode]
        } {{the value of STATUS has a newline or a NUL byte} {ZTCL SERVICE TEXT}}
        error {ztcl::service notify} {wrong # args: should be "ztcl::service notify name=value ?name=value ...?"} {TCL WRONGARGS}
        error {ztcl::service notify READY} {bad assignment "READY": must be NAME=VALUE} {ZTCL SERVICE TEXT}
        error {ztcl::service notify STATUS=[string repeat x 4096]} {the message has more than 4096 bytes} {ZTCL SERVICE LENGTH}
    }
    subcommand watchdog {
        synopsis {ztcl::service watchdog}
        summary {Gives the time in which the manager wants a sign of life.}
        description {
            Gives the time of `WATCHDOG_USEC` in milliseconds. Send `WATCHDOG=1` in half of this time. After the time with no sign of life, systemd ends the service, and starts it again when its unit says so.

            The result is 0 when `WATCHDOG_USEC` is not set, and when `WATCHDOG_PID` is the number of another process.
        }
        returns {The time in milliseconds, or 0 when no watchdog waits for this process.}
        example {
            ztcl::service watchdog
        } 0
        error {ztcl::service watchdog 1} {wrong # args: should be "ztcl::service watchdog"} {TCL WRONGARGS}
    }
}
