<!-- area: Modules -->
- An interpreter whose DNS lookups time out does not stop the lookups of the others. At most 8 lookups of an interpreter with its children run at once, and 64 of the process. More lookups wait for their turn, and the event loop goes on. Before, 16 slow names of one child made each lookup of the program wait in its call (#2600).
