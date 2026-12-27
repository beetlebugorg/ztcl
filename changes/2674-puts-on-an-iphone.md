<!-- area: Platforms -->
- **Fix the end of an app on an iPhone or iPad at its first `std.debug.print`** (#2674). An app that prints the text of `puts` this way stopped at the first `puts` of a script. The text now goes to the standard error of the app.
