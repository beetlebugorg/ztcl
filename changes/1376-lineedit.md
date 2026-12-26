<!-- area: Modules -->
- **Add `ztcl::lineedit`, the line editor of the shell for scripts** (#1376). A script asks for one input, with a history, a menu of candidates at Tab, paste, and more than one line. With `-async`, the input line stays at the bottom while `puts` writes above it. It needs the capability `tui`.
