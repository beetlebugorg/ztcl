<!-- area: Core -->
- **observe service and memory counts:** (#2484) a request of the observe service writes the stack of procs on a stack of its own on x86-64 and arm64 Linux and macOS. The words of the native stack stay as with no request, so the collector keeps the same blocks, and the memory count with the service on equals the count with it off.
