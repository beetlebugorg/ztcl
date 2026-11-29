# The command reference: coroinject. The format is in
# docs/dev/reference-format.md.

command coroinject {
    area procs
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {coroinject CORONAME COMMAND ?ARG ...?}
    summary {Puts a command in a waiting coroutine, to run at its next resume.}
    description {
        Puts COMMAND with the ARG words in the coroutine CORONAME, which waits in `yield` or `yieldto`. Nothing runs now. At the next call of the coroutine, the command runs in the coroutine, in the place where it waits, with two more words: the name of the command where it waits, `yield` or `yieldto`, and the value of the call. The result of the command is the result of that `yield` or `yieldto`.

        With more than one `coroinject` before a resume, the command put in last runs first, and its result is the value of the next one.

        The command is in Tcl 9.1 only. In Tcl 8.6 use `tcl::unsupported::inject`.
    }
    returns {An empty string.}
    see {coroprobe coroutine yield tcl::unsupported::inject}
    argument CORONAME {
        type {command name}
        summary {A coroutine that waits.}
    }
    argument COMMAND {
        type {command name}
        summary {The command to run at the next resume.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of COMMAND, before the two words that the resume adds.}
    }
    example {
        coroutine c apply {{} {return [yield]}}
        coroinject c apply {{op v} {string toupper $v}}
        c hi
    } HI
    example {
        coroutine c17 apply {{} {return [yield]}}
        coroinject c17 apply {{op v} {list $op $v}}
        c17 val
    } {yield val}
    example {
        coroutine c18 apply {{} {return [yieldto list]}}
        coroinject c18 apply {{op v} {list $op $v}}
        c18 val
    } {yieldto val}
    example {
        coroutine c19 apply {{} {return [yield]}}
        coroinject c19 apply {{op v} {list 1 $v}}
        coroinject c19 apply {{op v} {list 2 $v}}
        c19 val
    } {1 {2 val}} -note {The command put in last runs first.}
    error {coroinject nope set x} {can only inject a command into a coroutine} NONE
    error {coroutine w apply {{} yield}; coroinject w} {wrong # args: should be "coroinject coroName cmd ?arg1 arg2 ...?"} {TCL WRONGARGS}
}
