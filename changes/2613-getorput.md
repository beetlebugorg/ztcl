<!-- area: Core -->
- **A failed allocation of a new array element leaves no empty element** (#2613): when the memory of the host ended while a script added an element of an array or of `env`, the array kept an element with no value. A host program that used the interpreter again could read it.
