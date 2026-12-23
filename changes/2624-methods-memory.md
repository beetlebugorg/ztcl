<!-- area: Core -->
- **Fix a memory limit that stopped a child for values of a method that had ended.** A method that makes a large list in each call, or a deep call of a procedure, could stop a child with `interp limit memory` while the child held only one such list. Procedures that fill a large dict can still be stopped too early (#2624).
