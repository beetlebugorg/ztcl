# The command reference: ztcl::csv. The format is in
# docs/dev/reference-format.md.

command ztcl::csv {
    area ztcl
    since 1.0.0-beta.26
    setup {package require ztcl::csv}
    synopsis {ztcl::csv SUBCOMMAND ?ARG ...?}
    summary {Reads and writes CSV text.}
    description {
        The commands for CSV text (RFC 4180). `read` gives the rows of a text, and `write` gives the text of rows. The index of the field ends is made with vectors, 64 bytes at a time.

        Load the module with `package require ztcl::csv`. It needs no capability. Each subcommand is also the command `ztcl::csv::NAME`.

        An error of the module has a code that starts with `ZT CSV`: `QUOTE` for a bad quote, with the row and the column in the message, `OPTION` for a bad option, and `LIMIT` for a text of 4 GiB or more.
    }
    returns {The result of the subcommand.}
    page modules/csv/
    names {ztcl::csv::read ztcl::csv::write ztcl::csv::gets}
    see {split join list dict}
    example {ztcl::csv read "a,b\n1,\"x,y\"\n"} {{a b} {1 x,y}}
    error {ztcl::csv bogus} {unknown or ambiguous subcommand "bogus": must be gets, read, or write} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand read {
        synopsis {ztcl::csv read ?-sep C? ?-quote C? ?-header BOOL? TEXT}
        summary {Gives the rows of a CSV text.}
        description {
            Gives a list of rows, each a list of fields. A quoted field loses its quotes, and a doubled quote in it becomes one. A line ends with a line feed or a carriage return and a line feed. With `-header 1`, the first row gives the keys and each other row is a dict.
        }
        returns {A list of rows.}
        example {ztcl::csv read -header 1 "k,v\na,1\n"} {{k a v 1}}
        error {ztcl::csv read "a,\"b"} {a quoted field with no closing quote in row 1 column 2} {ZT CSV QUOTE}
        option -sep {
            value C
            type string
            summary {Sets the byte between the fields.}
            description {One byte other than a line end and other than the quote. The default is `,`.}
            example {ztcl::csv read -sep {;} "a;b\n"} {{a b}}
            error {ztcl::csv read -sep ab x} {-sep must be one byte other than a line end, not "ab"} {ZT CSV OPTION}
        }
        option -quote {
            value C
            type string
            summary {Sets the byte that quotes a field.}
            description {One byte other than a line end and other than the separator. The default is `"`.}
            example {ztcl::csv read -quote ' {'x,y',z}} {{x,y z}}
            error {ztcl::csv read -quote {,} x} {-sep and -quote must differ} {ZT CSV OPTION}
        }
        option -header {
            value BOOL
            type boolean
            summary {Makes each row a dict with the keys of the first row.}
            description {With a true value, the first row gives the keys, and each other row is a dict. A short row gets empty values.}
            example {ztcl::csv read -header 1 "k,v\na,1\nb\n"} {{k a v 1} {k b v {}}}
            error {ztcl::csv read -header maybe x} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
    }

    subcommand write {
        synopsis {ztcl::csv write ?-sep C? ?-quote C? ROWS}
        summary {Gives the CSV text of a list of rows.}
        description {
            Writes each row with a line feed after it. Only a field with the separator, the quote, a carriage return, or a line feed gets quotes.
        }
        returns {The CSV text.}
        example {ztcl::csv write {{a b} {x,y z}}} "a,b\n\"x,y\",z\n"
        error {ztcl::csv write {"a}} {unmatched open quote in list} {TCL VALUE LIST QUOTE}
        option -sep {
            value C
            type string
            summary {Sets the byte between the fields.}
            description {One byte other than a line end and other than the quote. The default is `,`.}
            example {ztcl::csv write -sep {;} {{a b}}} "a;b\n"
            error {ztcl::csv write -sep ab {}} {-sep must be one byte other than a line end, not "ab"} {ZT CSV OPTION}
        }
        option -quote {
            value C
            type string
            summary {Sets the byte that quotes a field.}
            description {One byte other than a line end and other than the separator. The default is `"`.}
            example {ztcl::csv write -quote ' {{x,y}}} "'x,y'\n"
            error {ztcl::csv write -quote {,} {}} {-sep and -quote must differ} {ZT CSV OPTION}
        }
    }

    subcommand gets {
        synopsis {ztcl::csv gets ?-sep C? ?-quote C? CHAN VARNAME}
        summary {Reads one row of CSV from a channel.}
        capability channels
        flags {--allow file,channels}
        description {
            Reads lines of CHAN until its quotes close, puts the fields of the row in VARNAME, and gives their count, or -1 at the end of the channel, as `gets` does. A large file is read a row at a time. The options are those of `read`.
        }
        returns {The count of fields, or -1 at the end.}
        example {set f [file tempfile p]; puts $f "a,\"b\nc\""; seek $f 0; list [ztcl::csv gets $f row] $row [ztcl::csv gets $f row]} "2 {a {b\nc}} -1"
        error {ztcl::csv gets stdin} {wrong # args: should be "ztcl::csv gets ?-sep c? ?-quote c? chan varName"} {TCL WRONGARGS}
        option -sep {
            value C
            type string
            summary {Sets the byte between the fields.}
            description {As the option of `read`.}
            example {set f [file tempfile p]; puts $f "a;b"; seek $f 0; list [ztcl::csv gets -sep {;} $f row] $row} {2 {a b}}
            error {ztcl::csv gets -sep ab stdin row} {-sep must be one byte other than a line end, not "ab"} {ZT CSV OPTION}
        }
        option -quote {
            value C
            type string
            summary {Sets the byte that quotes a field.}
            description {As the option of `read`.}
            example {set f [file tempfile p]; puts $f "'a,b',c"; seek $f 0; list [ztcl::csv gets -quote ' $f row] $row} {2 {a,b c}}
            error {ztcl::csv gets -bogus 1 stdin row} {bad option "-bogus": must be -sep or -quote} {ZT CSV OPTION}
        }
    }
}
