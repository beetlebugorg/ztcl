<!-- area: Fixes -->
- **Fix slow DNS lookups of one interpreter that stop all others** (#2600): from the 17th lookup at once, `ztcl::dns resolve` and `socket -async` waited in the call, and the whole event loop stood still. Now the lookups wait in a queue, and each child interpreter has its own share of the threads.
