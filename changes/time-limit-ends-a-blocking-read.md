<!-- area: Security -->
- **A time limit of `interp limit` now ends a read that blocks.** A child that read from a socket or a pipe with no data held its parent for as long as the peer was quiet, also after its time was over. The read now ends with `time limit exceeded`. A write that waits for room, and a read through `ztcl::tls`, still wait.
