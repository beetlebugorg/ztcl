# The command reference: readFile. The format is in
# docs/dev/reference-format.md.

command readFile {
    area files
    since 1.0.0-beta.3
    tcl 9.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {readFile NAME ?MODE?}
    summary {Gives the whole content of a file.}
    description {
        Opens the file NAME, reads it to its end, closes it, and gives the content. The file closes also after an error of the read.

        MODE is `text` (the default) or `binary`, or a prefix of one of them. `text` reads with the defaults of `open`: the encoding UTF-8 and the translation `auto`, so each line end is `\n`. `binary` reads the bytes, each one as a character from U+0000 to U+00FF.

        The command is in Tcl 9.1 only. A new interpreter has no `readFile`: the host turns on the capability `channels`.
    }
    returns {The content of the file.}
    see {writeFile foreachLine open read}
    difference {In tclsh 9.1, `readFile`, `writeFile`, and `foreachLine` are procs, so `info body readFile` gives text there. In ztcl they are commands, and `info body` gives an error.}
    argument NAME {
        type path
        summary {The path of the file.}
    }
    argument MODE {
        type keyword
        optional
        default text
        values {text binary}
        summary {How to read the file: as text, or as bytes.}
        choice text {Decodes UTF-8, and makes each line end `\n`.}
        choice binary {Gives each byte as one character.}
    }
    example {writeFile r.txt "a\nb\n"; string length [readFile r.txt]} 4
    example {readFile r.txt} "a\nb\n"
    example {writeFile u.txt "é"; list [string length [readFile u.txt]] [string length [readFile u.txt binary]]} {1 2} -note {One character of two bytes in UTF-8.}
    example {writeFile e.txt ""; readFile e.txt} {}
    example {string length [readFile u.txt b]} 2 -note {A prefix of a mode is the mode.}
    error {readFile r.txt bogus} {bad mode "bogus": must be binary or text} {TCL LOOKUP MODE bogus}
    error {readFile nope.txt} {couldn't open "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
    error {info body readFile} {"readFile" isn't a procedure} {TCL LOOKUP PROCEDURE readFile}
    error {readFile} {wrong # args: should be "readFile filename ?mode?"} {TCL WRONGARGS}
}
