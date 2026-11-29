# The command reference: writeFile. The format is in
# docs/dev/reference-format.md.

command writeFile {
    area files
    since 1.0.0-beta.3
    tcl 9.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {writeFile NAME ?MODE? DATA}
    summary {Writes a string as the whole content of a file.}
    description {
        Opens the file NAME for writing, writes DATA, and closes it. A file that exists loses its old content, and a file that does not exist is made. No newline goes after DATA.

        MODE is `text` (the default) or `binary`, or a prefix of one of them. `text` writes with the defaults of `open`: the encoding UTF-8 and the line end of the platform, so each `\n` is `\r\n` on Windows. `binary` writes each character as one byte, the low 8 bits of its code.

        The command is in Tcl 9.1 only. A new interpreter has no `writeFile`: the host turns on the capability `channels`.
    }
    returns {An empty string.}
    see {readFile foreachLine open puts}
    difference {In tclsh 9.1, `writeFile` is a proc. In ztcl it is a command, and `info body` gives an error.}
    argument NAME {
        type path
        summary {The path of the file.}
    }
    argument MODE {
        type keyword
        optional
        default text
        values {text binary}
        summary {How to write the data: as text, or as bytes.}
        choice text {Encodes UTF-8, and writes the line end of the platform.}
        choice binary {Writes each character as one byte.}
    }
    argument DATA {
        type string
        summary {The new content of the file.}
    }
    example {writeFile w.txt hello; readFile w.txt} hello
    example {writeFile w.txt binary "a\nb\n"; file size w.txt} 4
    example {writeFile w.txt "é"; file size w.txt} 2 -note {One character of two bytes in UTF-8.}
    example {writeFile w.txt binary "é"; file size w.txt} 1
    example {writeFile w.txt long; writeFile w.txt x; readFile w.txt} x -note {The second write replaces the content.}
    error {writeFile w.txt bogus x} {bad mode "bogus": must be binary or text} {TCL LOOKUP MODE bogus}
    error {writeFile ../x.txt hi} {couldn't open "../x.txt": permission denied} {POSIX EACCES {permission denied}} -note {The path leaves the root folder.}
    error {writeFile w.txt} {wrong # args: should be "writeFile filename ?mode? data"} {TCL WRONGARGS}
}
