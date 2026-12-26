<!-- area: WebAssembly -->
- **A C package in the WebAssembly engine reads what it wrote** (#2618). A read of a channel that can seek first writes the output that waits, as the native build does. Before, the read gave the old bytes.
