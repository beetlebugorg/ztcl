Fix `chan copy` and `open |cmd &`.

- `chan copy` reports a script error of a reflected channel as `error reading "NAME": invalid argument` or `error writing "NAME": invalid argument`, as Tcl does.
- `open "|cmd &"` accepts the trailing `&`.
- A channel that opens on descriptor 0, 1, or 2 takes the standard name that a script closed.
