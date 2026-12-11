Pass 7 more tests of `namespace.test`.

- A `-map` of an ensemble with a repeated key keeps the last value.
- A name in `namespace eval` finds the global variable after `unset` of the namespace variable.
- A running proc keeps the value of a variable that `namespace delete` removes.
- `info commands` with a plain pattern lists the namespaces of the path, and a delete trace of a command runs while the command exists.
- A hidden command of a built-in ensemble runs with `interp invokehidden`.
