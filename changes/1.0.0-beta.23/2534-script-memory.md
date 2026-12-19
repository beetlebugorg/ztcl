- **Less memory for a parsed script and a compiled proc.** A parsed script keeps an exact copy of its list of commands, and a compiled proc keeps exact copies of its tables; the compiler builds them in scratch memory. The live bytes of the 61 procs of `ztcl code` go from 1,831,344 to 1,374,064 (#2534).
<!-- area: Core -->
