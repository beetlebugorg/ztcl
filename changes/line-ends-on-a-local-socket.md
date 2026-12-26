<!-- area: Compatibility -->
- **`puts` writes `\n` again when the output of the program is a local socket.** Node.js gives a program such a socket as its output, and `ztcl` wrote `\r\n` to it. A network socket keeps `\r\n`, as in Tcl.
