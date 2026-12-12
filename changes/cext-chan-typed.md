- **C packages:** a channel of ztcl that a C package reads, writes, or configures, and the channels of `Tcl_OpenFileChannel`, `Tcl_OpenTcpClient`, `Tcl_CreatePipe`, and `Tcl_GetChannelNamesEx`, now call the channel functions of ztcl directly. They evaluate no script, so a script that renames `read` or `puts` does not change them.
<!-- area: Compatibility -->
