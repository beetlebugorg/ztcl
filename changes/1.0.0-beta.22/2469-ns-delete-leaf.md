- **The destroy of a TclOO object no longer slows down with the count of live objects** (#2469): the delete of the namespace of the object reads only the members of that namespace when the namespace has no child, no ensemble, and no command but `my` and `myclass`. Before, each destroy read every namespace, command, and global variable. The compute units of such a delete are deterministic and the same with and without the JIT: they count the variables and the commands of the namespace, not the entries of the whole tables. The namespace goes from the table with a swap, so `namespace children` can give the other namespaces in a new order.

| Havlak (1 1 0 N), x86 box | main ms | new ms | main instr | new instr | tclsh ms |
|---|---|---|---|---|---|
| 3 trees | 3771 | 1822 | 40.9e9 | 18.0e9 | 56 |
| 10 trees | 86501 | 22909 | | | 195 |
<!-- area: Core -->
