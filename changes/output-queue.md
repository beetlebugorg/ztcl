<!-- area: Fixes -->
- **Output that waits is no longer lost when a script removes its `writable` handler.** On a channel with `-blocking 0`, `fileevent CHANNEL writable {}` ended the watch of the socket. The output that still waited did not go out until the next write or the `close`, with no error.
- **`writable` waits for the output queue.** The event came while output still waited, so a script that writes at each event filled the memory.
- **A long output queue is fast.** Each part that went out moved the whole rest of the queue. 30 MiB over a local socket took 8.3 s in a Debug build and take 1.0 s now.
