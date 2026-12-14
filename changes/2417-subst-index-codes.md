<!-- area: Core -->
- **subst:** a break, a continue, or a return in a command of the index
  of a variable acts on that variable, as in Tcl (#2417).
  `subst {a $v([return x]) b}` is `a x b`, and the script goes on.
