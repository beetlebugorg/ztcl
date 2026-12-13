- **A command value with no name** (#2395): `Interp.commandValue(text, f, ctx)` gives a string whose text is `text` and that runs the native command `f` with no lookup. `eval`, `uplevel`, `after`, and a list whose first item is the value run `f`. `info commands` does not list it, and the collector keeps the command while the string lives.
<!-- area: Embedding -->
