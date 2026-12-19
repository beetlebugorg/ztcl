- **A parsed command takes 104 bytes, down from 128.** The cache of a command name that is not a literal, such as `$obj`, is a record of its own, made at the first lookup of such a name. The live bytes of a compiled script drop by about 4% (#2534).
<!-- area: Core -->
