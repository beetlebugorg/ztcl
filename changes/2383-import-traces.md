<!-- area: Core -->
- **An imported command has its own rename and delete traces, as in Tcl.** A `trace add command` on an import no longer lands on the command it imports. The delete traces of an import run when the import goes: by `namespace forget`, by the delete of its namespace, or by the delete of the command it imports (namespace-56.6).
