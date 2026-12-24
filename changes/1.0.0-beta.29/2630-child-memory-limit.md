<!-- area: Core -->
- **Fix a memory limit that stopped a child for values it had dropped.** A child that made a large list, dict, string, or array and then dropped it could still be stopped at the limit of `interp limit memory`, after a call of a proc or a method, or at the start of its next script. The limit now counts only what the child still holds (#2624, #2630).
