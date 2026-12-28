<!-- area: Core -->
- **`interp cancel` and `thread::cancel -unwind` reach a script that runs in a child interpreter**, as in Tcl. Before, a script in a child of the canceled interpreter or thread ran on until it returned. `Interp.cancelEval` of an embedder does the same. A delete of an idle interpreter also stops the script that runs in a child of it.
