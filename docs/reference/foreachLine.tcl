# The command reference: foreachLine. The format is in
# docs/dev/reference-format.md.

command foreachLine {
    area files
    since 1.0.0-beta.3
    tcl 9.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {foreachLine VARNAME NAME BODY}
    summary {Runs a script one time for each line of a text file.}
    description {
        Opens the file NAME as text and runs BODY one time for each line, with the line and no newline in the variable VARNAME of the caller. BODY runs in the scope of the caller. An empty line is a line, and a last line with no newline is a line. An empty file runs BODY no time.

        `break` in BODY ends the loop, and `continue` goes to the next line. The file closes at the end, also after `break` and after an error of BODY.

        The command is in Tcl 9.1 only. A new interpreter has no `foreachLine`: the host turns on the capability `channels`.
    }
    returns {An empty string.}
    see {readFile gets foreach open}
    difference {In tclsh 9.1, `foreachLine` is a proc. In ztcl it is a command, and `info body` gives an error.}
    argument VARNAME {
        type {variable name}
        summary {The variable for each line, in the scope of the caller.}
    }
    argument NAME {
        type path
        summary {The path of the file.}
    }
    argument BODY {
        type script
        summary {The script to run for each line.}
    }
    example {writeFile l.txt "a\nb\n"; set n 0; foreachLine line l.txt {incr n}; set n} 2
    example {writeFile l.txt "a\n\nb"; set r {}; foreachLine line l.txt {lappend r "<$line>"}; set r} {<a> <> <b>} -note {The empty line is a line, and so is the last line with no newline.}
    example {set r {}; foreachLine line l.txt {if {$line eq ""} continue; lappend r $line}; set r} {a b}
    example {set r {}; foreachLine line l.txt {lappend r $line; break}; set r} a
    example {
        proc count {name} {
            set n 0
            foreachLine line $name { incr n }
            return $n
        }
        count l.txt
    } 3 -note {BODY sees the local variables of the proc.}
    example {catch {foreachLine line l.txt {error stop}}; llength [file channels file*]} 0 -note {The file closes after the error.}
    error {foreachLine line l.txt {error "bad line"}} {bad line} NONE
    error {foreachLine line nope.txt {}} {couldn't open "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
    error {foreachLine line l.txt} {wrong # args: should be "foreachLine varName filename body"} {TCL WRONGARGS}
}
