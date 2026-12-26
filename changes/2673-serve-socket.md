<!-- area: Tools -->
- **A handler of `ztcl serve` can open sockets** (#2673). `--allow socket` turns it on, and `--net` is its network policy. The lookup of a name, a connect, a TLS handshake, a read, and a write each end at `--time`, so a peer that says nothing does not hold a worker.
- **`ztcl_set_wait_limit` holds for sockets, TLS, name lookups, and child interpreters** (#2673). A wait past the limit gives the error code `TCL LIMIT WAIT`. A reset of an interpreter keeps the name servers and the time limit of its lookups.
- **A handler of `ztcl serve` has at most 64 open descriptors** (#2673). The files, pipes, and sockets of its children count too. The next one gives the error code `ZTCL LIMIT CHANNELS`.
  - The root folder of each child interpreter counts too, so a handler cannot take the descriptors of the server with many children.
