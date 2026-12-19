- **Deleting many objects with variables no longer slows each lookup of a global variable**: the index of the global frame rehashes out the names of deleted variables. havlak (`1 1 30 10`) runs in 11.2 s, down from 20.2 s (#2518).
<!-- area: Core -->
