- **Fixed:** on Windows `exec` puts an argument in quotes only when it is empty or has a space or a tab, as in Tcl: `a="b"` reaches the program as `a=\"b\"` on its command line.
<!-- area: Compatibility -->
