# Module `ztcl::service`

`ztcl::service` reports to systemd that a service is ready and alive. A unit with `Type=notify` counts as started when the script says so, and with `WatchdogSec=` systemd starts the service again when its event loop hangs.

```tcl
proc alive {ms} {
    ztcl::service notify WATCHDOG=1
    after $ms [list alive $ms]
}

socket -server accept -myaddr 127.0.0.1 8080
ztcl::service notify READY=1 "STATUS=Listening on 8080"
set every [ztcl::service watchdog]
if {$every > 0} {alive [expr {$every / 2}]}
vwait forever
```

The unit of this service:

```ini
[Service]
Type=notify
WatchdogSec=30
Restart=on-failure
ExecStart=/usr/local/bin/ztcl --allow service,socket,channels /opt/app/server.tcl
```

The command is not a package: it exists when the embedder turns on the capability `service`, and it is absent otherwise. A child interp has it only when its parent has it.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::service)
[//]: # (end commands)

## The socket

systemd gives the service the path of a socket in the variable `NOTIFY_SOCKET`. The host reads the variable, and `notify` sends one datagram to that socket. The process of the service sends it, so the default `NotifyAccess=main` of a unit with `Type=notify` is enough.

With no `NOTIFY_SOCKET`, `notify` sends nothing and gives 0. That is the case in a terminal, under another service manager, and on macOS and Windows. So the same script runs in each place.

`watchdog` reads `WATCHDOG_USEC` and `WATCHDOG_PID`. It gives 0 when `WATCHDOG_PID` is the number of another process: a program that a service starts gets the variables too, and systemd does not wait for it.

## Errors

| `-errorcode` | Message |
|---|---|
| `TCL WRONGARGS` | `wrong # args: should be "ztcl::service notify name=value ?name=value ...?"` |
| `ZTCL SERVICE TEXT` | `bad assignment "READY": must be NAME=VALUE`, or `the value of STATUS has a newline or a NUL byte` |
| `ZTCL SERVICE LENGTH` | `the message has more than 4096 bytes` |
| `ZTCL SERVICE FAILED` | `could not notify the service manager: ` and the cause: no socket takes the message, its queue is full for a second, or `NOTIFY_SOCKET` is not the path of a Unix socket |

## Security

- The capability opens the socket of `NOTIFY_SOCKET` and no other one. The script gives no path and sees none, and it gets neither `socket` nor `env`.
- A script with the capability speaks for the service: it can send each assignment of `sd_notify(3)`, such as `STOPPING=1`.
- A value with a newline is an error, so a text from outside in `STATUS=` cannot add a second assignment.
