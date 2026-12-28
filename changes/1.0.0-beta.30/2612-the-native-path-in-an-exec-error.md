<!-- area: Platforms -->
- **On Windows, `exec` names a missing program with backslashes** (#2612). `exec C:/a/x.exe` gives `couldn't execute "C:\a\x.exe": no such file or directory`, as Tcl does. exec-win-2.1 and 3.1 of the Tcl 9.1 suite pass.
