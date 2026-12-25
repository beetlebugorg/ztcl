<!-- area: Core -->
- **Fix a memory limit that stopped a child for values it no longer had.** The lists and strings of a procedure that had returned could still count for the limit of `interp limit memory`, until another call replaced them. A child that made one large list in each call was stopped in its second call (#2624).
