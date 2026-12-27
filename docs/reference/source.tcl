# The command reference: source. The format is in
# docs/dev/reference-format.md.

command source {
    area files
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {source ?-encoding NAME? FILE}
    summary {Runs the script of a file, and gives the result of its last command.}
    description {
        Reads FILE and runs it as a script in the current scope: at the top level it makes global variables and procs, and in a proc it sets the local variables of the proc. The result is the result of the last command of the file, or the value of a `return` at the top level of the file. An empty file gives an empty string.

        The file is UTF-8 unless `-encoding` names another encoding. A byte order mark at the start of the file is not part of the script, and the character ^Z (U+001A) ends the script. During the run, `info script` gives FILE.

        An error of the script is an error of `source`, and the stack trace names the file and the line, as in `(file "e.tcl" line 2)`.

        A new interpreter has no `source`: the host turns on the capability `channels`.
    }
    returns {The result of the last command of the file.}
    see {{info script} package eval open}
    argument FILE {
        type path
        summary {The path of the script file.}
    }
    example {
        set f [open lib.tcl w]
        puts $f {proc greet {name} {return "hi $name"}}
        puts $f {set loaded yes}
        close $f
        source lib.tcl
    } yes
    example {greet bob} {hi bob}
    example {set f [open r.tcl w]; puts $f "return 42\nset x 1"; close $f; source r.tcl} 42 -note {A return at the top level of the file ends the script.}
    example {set f [open s.tcl w]; puts $f {info script}; close $f; source s.tcl} s.tcl
    example {
        set f [open v.tcl w]; puts $f {set local 1}; close $f
        proc load {} { source v.tcl; info exists local }
        load
    } 1 -note {In a proc, the script sets the local variables of the proc.}
    example {set f [open z.tcl wb]; puts -nonewline $f "set z 1\x1aset z 2"; close $f; source z.tcl} 1 -note {The script ends at ^Z.}
    example {set f [open bom.tcl wb]; puts -nonewline $f "\xef\xbb\xbfset b 5"; close $f; source bom.tcl} 5
    example {
        set f [open e.tcl w]; puts $f "set a 1\nerror oops"; close $f
        catch {source e.tcl} m o
        lindex [split [dict get $o -errorinfo] \n] 3
    } {    (file "e.tcl" line 2)}
    error {source e.tcl} {oops} NONE
    error {source nope.tcl} {couldn't read file "nope.tcl": no such file or directory} {POSIX ENOENT {no such file or directory}}
    error {source -bogus x} {wrong # args: should be "source ?-encoding name? fileName"} {TCL WRONGARGS}
    error {source} {wrong # args: should be "source ?-encoding name? fileName"} {TCL WRONGARGS}

    option -encoding {
        value NAME
        type {encoding name}
        default utf-8
        summary {The encoding of the file.}
        description {Decodes the bytes of the file with the encoding NAME, one of `encoding names`. The option has no prefix form.}
        example {set f [open l.tcl wb]; puts -nonewline $f "set l \xe9"; close $f; source -encoding iso8859-1 l.tcl; scan $l %c} 233 -note {The byte E9 is é in ISO 8859-1.}
        error {set f [open l.tcl wb]; puts -nonewline $f "set l \xe9"; close $f; source -encoding bogus l.tcl} {unknown encoding "bogus"} {TCL LOOKUP ENCODING bogus}
        error {source -enc utf-8 l.tcl} {bad option "-enc": must be -encoding} {TCL LOOKUP INDEX option -enc}
    }
}
