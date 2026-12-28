<!-- area: Compatibility -->
- **Three file commands give the answer of tclsh** (#2617). They are different only with the real paths of the host.
  - An empty path gives `no such file or directory`, and `file delete ""` gives no error. Before, both gave `input/output error`.
  - `file home USER` and `file tildeexpand ~USER` find each user of macOS. Before, they found only the users of `/etc/passwd`.
  - `file rename` and `file copy` take a symbolic link whose target is missing. A link at the new name counts as a file: without `-force` it is an error, and with `-force` the new file takes its place. Before, `file copy -force` wrote through the link into its target, and `file rename` replaced a link with a missing target without `-force`.
