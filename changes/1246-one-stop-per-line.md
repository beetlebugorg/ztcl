- **A breakpoint stops one time on a line** (#1246): `ztcl debug --dap` stopped a second time on the line of a command with a nested command, such as `set k [f 1]`, when the outer command ran on the general path. That path runs each command of the top level, and each command when the inline forms are off.
<!-- area: Tools -->
