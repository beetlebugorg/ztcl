<!-- area: Core -->
- **`info frame` after `append`: only a literal with a backslash-newline** (#2383): the line of a script built from a literal counts the backslash-newlines of the literal only when the literal itself has one, so a short word such as `set` at the start of a script moves no line.
