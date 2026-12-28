<!-- area: Core -->
- **Fix a script that ran on after a script deleted its interpreter**, when a `catch` in another interpreter took the error. A cancel now gives one error, as in Tcl: a `catch` around the call sees it, and the script after it runs on. The result word of `interp cancel` is for the named interpreter only. An idle interpreter below a canceled one gives the error at its next script.
- **Fix the command of a deleted child that stayed** when it had an import or an execution trace, or was hidden.
