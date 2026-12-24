<!-- area: Compatibility -->
- **Names and procs as in tclsh** (#2636, #2637, #2638, #2642, #2644):
  - A last parameter `args` with a default value gets all the words that are left, and `info default` gives the default value.
  - A name with more than two colons in a row, such as `::a::::b::x`, names the same variable or proc as `::a::b::x`.
  - `info args`, `info body`, `info default`, and `info procs` work for a proc with an execution trace.
  - In Tcl 8.6, `incr` and `array set` find a relative name such as `a::v` in the global namespace, as `set` does.
  - A variable that `variable x` declares goes with its namespace: `info vars` does not list it in a new namespace of the same name.
