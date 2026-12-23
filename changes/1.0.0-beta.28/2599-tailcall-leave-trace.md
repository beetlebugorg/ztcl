<!-- area: Core -->
- **A tail call runs after the `leave` traces of the proc that schedules it** (#2599), as in Tcl. The traces get the code 0 and an empty result, and the step traces of the proc do not watch the new command. Before, the traces ran after the tail call, with its result.
