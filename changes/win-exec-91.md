- **exec on Windows follows the other platforms:** in Tcl 9.1 mode the text of `<<` goes out in the system encoding and the output comes back in it; with no input redirection the first program reads the standard input of the application; and a pipeline of `&` keeps running when `ztcl` acts as tclsh and ends.
<!-- area: Platforms -->
