- **Fixed:** on Windows `ztcl lsp` gives a file URI such as `file:///C:/w/x.tcl` for a path, and reads one with the colon as `%3A` or a server host (`file://srv/share/x.tcl`) as its path. A file that the editor reports by `workspace/didChangeWatchedFiles` under a root with `\` joins the index.
<!-- area: Tooling -->
