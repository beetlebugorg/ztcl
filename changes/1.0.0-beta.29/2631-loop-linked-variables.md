- **A loop sees each change of a variable that has two names**: with the
  JIT, a counted loop with `lindex $list $i` gave wrong items after a `set`
  through a name that `upvar` had linked to the list, to the counter, or to
  the end of the loop. A loop at the top level counted wrong when two of its
  variables got linked after its first run. (#2631)
