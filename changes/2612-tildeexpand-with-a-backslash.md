<!-- area: Compatibility -->
- **Fix `file tildeexpand ~\foo` on Windows** (#2612). A backslash ends the name of the user, as a slash does, so `~\foo` is `foo` in the home folder, as in Tcl.
