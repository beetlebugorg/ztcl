# The command reference: ztcl::highlight. The format is in
# docs/dev/reference-format.md.

command ztcl::highlight {
    area ztcl
    since 1.0.0-beta.28
    setup {package require ztcl::highlight}
    synopsis {ztcl::highlight LANGUAGE TEXT}
    synopsis {ztcl::highlight language FILENAME ?FIRSTLINE?}
    synopsis {ztcl::highlight languages}
    summary {Gives the ranges of source code with their class, such as keyword or string.}
    description {
        Gives a flat list `START END CLASS ...` for the source code TEXT. START is the offset of the first character of a range, and END is the offset after its last character. The ranges are in order and do not overlap, and text with no class is in no range.

        CLASS is one of `keyword`, `string`, `comment`, `number`, `function`, `type`, `operator`, `punct`, `variable`, `builtin`, `heading`, and `link`. In a diff, an added line is `string`, a removed line is `keyword`, a `@@` line is `heading`, and the lines about the files are `comment`.

        The scanner has no grammar, so a class can be wrong. The scan stops at 1 MB, and the rest of TEXT has no class. Load the module with `package require ztcl::highlight`. It needs no capability.
    }
    returns {A list of ranges, the name of a language, or the list of the languages.}
    cost {One compute unit for each 1,024 bytes and one for each 64 ranges.}
    page modules/highlight/
    see {ztcl::markdown ztcl::text}
    argument LANGUAGE {
        type string
        summary {A name from `ztcl::highlight languages`.}
    }
    argument TEXT {
        type string
        summary {The source code.}
    }
    example {ztcl::highlight c "int x = 1;"} {0 3 type 6 7 operator 8 9 number 9 10 punct}
    example {
        set text {puts "hi" ;# done}
        lmap {start end class} [ztcl::highlight tcl $text] {list $class [string range $text $start $end-1]}
    } {{builtin puts} {string {"hi"}} {comment {# done}}}
    example {ztcl::highlight diff "-old\n+new"} {0 4 keyword 5 9 string}
    error {ztcl::highlight cobol {}} {ztcl::highlight: no language "cobol"} {ZT HIGHLIGHT LANGUAGE}
    error {ztcl::highlight c} {wrong # args: should be "ztcl::highlight language text"} {TCL WRONGARGS}

    subcommand language {
        synopsis {ztcl::highlight language FILENAME ?FIRSTLINE?}
        summary {Gives the language of a file from its name or its first line.}
        description {
            The extension of FILENAME gives the language, with no regard to case. With no known extension, the program of a `#!` line in FIRSTLINE gives it, also after `env` and with a version, such as `python3.14`. The command does not read the file.
        }
        returns {The name of a language. It is `text` when the extension and the program are not known.}
        argument FILENAME {
            type path
            summary {The name or the path of the file.}
        }
        argument FIRSTLINE {
            type string
            optional
            summary {The first line of the file, or its full text.}
        }
        example {ztcl::highlight language src/main.zig} zig
        example {ztcl::highlight language configure "#!/bin/sh"} sh
        example {ztcl::highlight language README} text
        error {ztcl::highlight language} {wrong # args: should be "ztcl::highlight language fileName ?firstLine?"} {TCL WRONGARGS}
    }

    subcommand languages {
        synopsis {ztcl::highlight languages}
        summary {Gives the names of the languages.}
        description {Gives each value of LANGUAGE.}
        returns {A list of names.}
        example {ztcl::highlight languages} {tcl c cpp zig go rust python javascript typescript json sh markdown yaml toml diff html css sql text}
        error {ztcl::highlight languages x} {wrong # args: should be "ztcl::highlight languages"} {TCL WRONGARGS}
    }
}
