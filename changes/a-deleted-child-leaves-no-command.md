<!-- area: Core -->
- **Fix a crash after a delete of a child interpreter** that stopped half way: a limit was reached, or a delete trace made a new child with the same name. A copy of its command now gives the error `invalid command name`.
- **Fix a delete of an interpreter that did not end**, when the end of each of its children made a new one.
