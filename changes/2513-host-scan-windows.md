<!-- area: Platforms -->
- **The stack scan on Windows** (#2513): a collection read only 128 bytes above the frame of an embedder that called `enterHost`, so it could free a value that a large frame of the host held. On Windows the scan now reads to the top of the running stack.
