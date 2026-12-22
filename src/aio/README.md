# `src/aio`: the I/O loop

This folder has a small I/O loop for one thread. Code gives it an operation, such as "read from this socket", and a callback. The loop runs the callback when the operation ends. One interface has four backends: io_uring and epoll on Linux, kqueue on macOS, and I/O completion ports on Windows.

The loop has no Tcl in it. Today the test server and the load tool of HTTP/2 use it (`../h2/serve.zig` and `../h2/load.zig`). The Tcl commands `after`, `vwait`, and `fileevent` use another event loop, in `../event.zig`.

## How it works

The path of one read on Linux with epoll:

1. The caller fills a `Completion` with `.op = .{ .read = ... }` and a callback, and calls `Loop.submit` in `aio.zig`.
2. `epoll.zig` tries the read at once. When data is there, the operation is done. When it is not, the completion waits in a table for its descriptor.
3. `Loop.run` waits for the system. When the socket has data, the backend reads it.
4. `Loop.finish` puts the count of bytes in `result` and runs the callback. The callback can submit the same completion again.

With io_uring and on Windows, the system does the read and reports its end.

## Where to look

| To change | Open |
|---|---|
| The operations and the interface | `aio.zig` |
| One backend | `uring.zig`, `epoll.zig`, `kqueue.zig`, or `iocp.zig` |
| A system call | `sys.zig`, and `win.zig` for Windows |

## What to watch out for

- The caller owns the completion and its buffer until the callback runs. Do not free or reuse them earlier.
- A callback runs only inside `run`, also when the operation ended at once in `submit`.
- `result` is a negative errno after an error. A canceled operation gives `-ECANCELED`, and its callback still runs.
- A descriptor must be non-blocking.
- epoll and kqueue allow one operation that reads and one that writes at a time on a descriptor.
- The limits of a script do not apply here. The code that uses the loop sets its own.

## How to test it

`zig build aio-test` runs `tests.zig` on each backend of the system. On Linux and macOS, `zig build test` runs it too. `zig build aio-stress -- --conns N --seconds S` keeps many connections busy and checks for leaks.

## More

[stdlib.md](../../docs/dev/stdlib.md) has the plan. [Task 07](../../docs/dev/stdlib-tasks/07-event-on-aio.md) describes the event loop of Tcl on `aio`.
