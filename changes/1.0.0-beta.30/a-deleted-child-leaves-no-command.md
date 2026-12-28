<!-- area: Core -->
- **Fix a crash after a delete of a child interpreter** that stopped half way: a limit was reached, or a delete trace made a new child with the same name. A copy of its command now gives the error `invalid command name`.
- **Fix a delete of an interpreter that did not end**, when the end of each of its children made a new one.
- **Fix a crash when a handler or a trace deletes an interpreter that a command works on**: the handler of a channel, a delete trace of an import, or a close, a transfer, or a `chan pop` that runs the handler of another interpreter.
- **Fix a crash after an `interp create` that reached a memory limit.**
