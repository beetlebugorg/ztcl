- **`interp eval` and the aliases pass strings with no copy** (#2473): an interpreter and its children share one heap, so a word or a result goes to the other interpreter as the same bytes. `bench/interpeval.tcl` sends a page of 44 KB to a child 3,000 times. It takes 4 ms in place of 14 ms, and tclsh 8.6 takes 7 ms.
<!-- area: Core -->
