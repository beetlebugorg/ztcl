# The command reference: regsub. The format is in
# docs/dev/reference-format.md.

command regsub {
    area strings
    since 1.0.0-beta.1
    synopsis {regsub ?OPTION ...? EXP STRING SUBSPEC ?VARNAME?}
    summary {Replaces the matches of a regular expression in a string.}
    description {
        Finds the first match of the regular expression EXP in STRING, as `regexp` does, and gives STRING with SUBSPEC in place of the match. With `-all` it replaces each match. A STRING with no match comes back as it is.

        In SUBSPEC, `&` and `\0` are the text of the match, and `\1` to `\9` are the text of a group in parentheses. A group that has no part in the match, or that EXP does not have, gives an empty string. `\&` is a plain `&`, and `\\` is one backslash. Put SUBSPEC in braces, so that the Tcl parser does not change its backslashes.

        With VARNAME, `regsub` puts the new string in the variable and gives the count of replacements. The variable gets STRING also when there is no match.

        The options come before EXP, and `--` ends them. A unique prefix of an option is the option.
    }
    returns {The new string, or with VARNAME the count of replacements.}
    see {regexp {string map} {string replace} subst}
    release {Tcl 9.1 has the option `-command`. In Tcl 8.6 it is a bad option.}
    release {In Tcl 9.1 the message of a bad regular expression starts with `cannot compile`, and in Tcl 8.6 with `couldn't compile`.}
    argument EXP {
        type {regular expression}
        summary {The pattern to find, with the syntax of `regexp`.}
    }
    argument STRING {
        type string
        summary {The text to change.}
    }
    argument SUBSPEC {
        type string
        summary {The text in place of each match, with `&` and `\0` to `\9`, or a command prefix with `-command`.}
    }
    argument VARNAME {
        type {variable name}
        optional
        summary {A variable for the new string, which makes the result the count of replacements.}
    }
    example {regsub {a} banana A} bAnana
    example {regsub -all {\s+} "a   b  c" " "} {a b c}
    example {regsub -all {#(\w+)} "x #a #b" {<\1>}} {x <a> <b>}
    example {regsub -all {a} banana {[&]}} {b[a]n[a]n[a]}
    example {regsub -all {(a)(n)} banana {\2\1}} bnanaa
    example {regsub -all {a} banana {\&}} b&n&n&
    example {regsub -all a banana A v} 3
    example {regsub -all a banana A v; set v} bAnAnA
    example {regsub -all x banana A v; set v} banana -note {With no match, the variable gets STRING.}
    example {regsub -all {} abc -} -a-b-c -note {An empty pattern with -all puts SUBSPEC before each character, and not at the end, as Tcl does.}
    example {regsub -all {x*} abc -} -a-b-c- -note {An empty match at each place between characters and at the end.}
    error {regsub ( a b} {cannot compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 9.1
    error {regsub ( a b} {couldn't compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 8.6
    error {regsub -bogus a b c} {bad option "-bogus": must be -all, -command, -expanded, -line, -linestop, -lineanchor, -nocase, -start, or --} {TCL LOOKUP INDEX switch} -tcl 9.1
    error {regsub -bogus a b c} {bad option "-bogus": must be -all, -nocase, -expanded, -line, -linestop, -lineanchor, -start, or --} {TCL LOOKUP INDEX switch} -tcl 8.6
    error {regsub a b} {wrong # args: should be "regsub ?-option ...? exp string subSpec ?varName?"} {TCL WRONGARGS}

    option -all {
        type flag
        summary {Replaces each match in place of the first one.}
        description {Replaces each match that does not overlap the one before it, from the start of STRING to the end. With VARNAME the result is the count of matches.}
        example {regsub -all {a} banana A} bAnAnA
        example {regsub -all {x*} abc -} -a-b-c-
        noerrors {A flag has no value to check.}
    }
    option -nocase {
        type flag
        summary {Matches letters with no regard to case.}
        description {Upper case and lower case letters of EXP and of STRING match each other. The text of `&` and of a group is the text of STRING as it is.}
        example {regsub -nocase -all A banana X} bXnXnX
        example {regsub -nocase {(B)} abc {<\1>}} a<b>c
        noerrors {A flag has no value to check.}
    }
    option -start {
        value INDEX
        type index
        default 0
        summary {Starts the search at an index of STRING.}
        description {The search starts at INDEX, and the characters before INDEX are in the result as they are. `^` does not match at INDEX unless INDEX is 0.}
        example {regsub -start 2 a banana A} banAna
        example {regsub -start 2 -all a banana A} banAnA
        example {regsub -all -nocase -start 1 {B} BbB x} Bxx
        error {regsub -start x a b c} {bad index "x": must be integer?[+-]integer? or end?[+-]integer?} {TCL VALUE INDEX}
    }
    option -line {
        type flag
        summary {Makes the newlines of STRING the ends of lines: both -linestop and -lineanchor.}
        description {With `-line`, `^` and `$` match at the ends of each line, and `.` and a set with `^` do not match a newline, as for `regexp -line`.}
        example {regsub -line -all {^} "a\nb" >} ">a\n>b"
        example {regsub -all {^} "a\nb" >} ">a\nb"
        noerrors {A flag has no value to check.}
    }
    option -linestop {
        type flag
        summary {Stops `.` and a set with `^` at a newline.}
        description {With `-linestop`, `.` and a set such as `[^a]` do not match a newline.}
        example {regsub -linestop {a.c} "a\nc" X} "a\nc"
        noerrors {A flag has no value to check.}
    }
    option -lineanchor {
        type flag
        summary {Makes `^` and `$` match at the start and at the end of each line.}
        description {With `-lineanchor`, `^` also matches after each newline, and `$` before each newline.}
        example {regsub -lineanchor {^c} "a\nc" X} "a\nX"
        noerrors {A flag has no value to check.}
    }
    option -expanded {
        type flag
        summary {Ignores the white space and the `#` comments of EXP.}
        description {With `-expanded`, white space in EXP is no part of the pattern, and `#` starts a comment to the end of the line, as for `regexp -expanded`.}
        example {regsub -expanded {a # the letter a} abc X} Xbc
        noerrors {A flag has no value to check.}
    }
    option -command {
        type flag
        tcl 9.1
        summary {Makes SUBSPEC a command prefix that gives the text of each replacement.}
        description {
            With `-command`, SUBSPEC is a command prefix, and it has no `&` or backslash rules. For each match, `regsub` adds the text of the match and of each group as words to the prefix, runs the command, and puts its result in place of the match. An error of the command is the error of `regsub`.

            An empty prefix is an error. A command that does not exist is an error at the first match, so a STRING with no match gives no error.
        }
        example {regsub -command -all a banana {string toupper}} bAnAnA
        example {regsub -all -command {\d+} "a1 b22" {expr 2*}} {a2 b44}
        example {regsub -all -command {(a)(n)} banana {apply {{m x y} {return $y$x}}}} bnanaa
        example {regsub -command a xyz nosuchcommand} xyz
        error {regsub -command -all a banana nosuchcommand} {invalid command name "nosuchcommand"} {TCL LOOKUP COMMAND nosuchcommand}
        error {regsub -command -all a banana {}} {command prefix must be a list of at least one element} {TCL OPERATION REGSUB CMDEMPTY}
        error {regsub -command {string toupper} banana} {wrong # args: should be "regsub ?-option ...? exp string subSpec ?varName?"} {TCL WRONGARGS}
    }
}
