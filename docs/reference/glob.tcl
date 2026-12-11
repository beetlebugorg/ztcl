# The command reference: glob. The format is in
# docs/dev/reference-format.md.

command glob {
    area files
    since 1.0.0-beta.1
    capability file
    flags {--root . --allow channels,file}
    synopsis {glob ?OPTION ...? PATTERN ?PATTERN ...?}
    summary {Gives the names of the files that match glob patterns.}
    description {
        Gives a list of the paths of the files and folders that match each PATTERN. A pattern has the characters of `string match`: `*` for any run of characters, `?` for one character, and `[chars]` for one of a set. It also has `{a,b}` for one of a list of words. A `/` in a pattern goes into folders: `*/*.tcl` matches the Tcl files one folder down.

        A relative pattern starts at the working folder, and its matches are relative paths. A `*` does not match a name that starts with `.`: the pattern `.*` matches those, `.` and `..` among them. A backslash quotes the next character, so `\*` matches a `*` and `\{` a brace. A pattern that ends in `/` matches folders, and each match keeps the `/`. An empty pattern gives `.`. The order of the matches is the order of the folder, so use `lsort` for a fixed order. A pattern with no match adds no path.

        When no pattern matches, Tcl 9.1 gives an empty list, and Tcl 8.6 gives an error unless `-nocomplain`. The options come before the patterns, and `--` ends them.

        A new interpreter has no `glob`: the host turns on the capability `file`.
    }
    returns {A list of paths.}
    see {{file join} {file tail} {string match} lsort cd}
    release {With no match, Tcl 8.6 gives the error `no files matched glob pattern`, and Tcl 9.1 gives an empty list.}
    argument PATTERN {
        type {glob pattern}
        repeats
        summary {A pattern of paths.}
    }
    example {file mkdir w/src; cd w; foreach n {a.tcl b.tcl c.txt src/x.tcl} {close [open $n w]}} {} -note {The examples of this page run in the folder w with these files.}
    example {lsort [glob *.tcl]} {a.tcl b.tcl}
    example {lsort [glob *]} {a.tcl b.tcl c.txt src}
    example {glob */} src/ -note {A pattern that ends in `/` matches only folders.}
    example {lsort [glob *.{tcl,txt}]} {a.tcl b.tcl c.txt}
    example {lsort [glob {[ab].tcl}]} {a.tcl b.tcl}
    example {lsort [glob */*.tcl]} src/x.tcl
    example {lsort [glob /w/*.txt]} /w/c.txt -note {An absolute pattern gives absolute paths.}
    example {lsort [glob a.tcl nope.tcl]} a.tcl -note {One pattern matches, so there is no error in either release.}
    example {glob *.none} {} -tcl 9.1
    error {glob *.none} {no files matched glob pattern "*.none"} {TCL OPERATION GLOB NOMATCH} -tcl 8.6
    error {glob -bogus *} {bad option "-bogus": must be -directory, -join, -nocomplain, -path, -tails, -types, or --} {TCL LOOKUP INDEX option -bogus}
    error {glob -t *} {ambiguous option "-t": must be -directory, -join, -nocomplain, -path, -tails, -types, or --} {TCL LOOKUP INDEX option -t}
    error "glob \"a\{\"" {unmatched open-brace in file name} {TCL OPERATION GLOB BALANCE}
    error {glob} {no files matched glob patterns ""} {TCL OPERATION GLOB NOMATCH} -tcl 8.6 -note {With no pattern, as in Tcl 8.6. In Tcl 9.1 it gives an empty list.}
    example {glob} {} -tcl 9.1
    error {glob nope* nah*} {no files matched glob patterns "nope* nah*"} {TCL OPERATION GLOB NOMATCH} -tcl 8.6
    error {glob -tails *} {"-tails" must be used with either "-directory" or "-path"} {TCL OPERATION GLOB BADOPTIONCOMBINATION}
    error {glob -directory a -directory b *} {"-directory" may only be used once} {TCL OPERATION GLOB BADOPTIONCOMBINATION}
    error {glob -path a -directory b *} {"-directory" cannot be used with "-path"} {TCL OPERATION GLOB BADOPTIONCOMBINATION}
    error {glob -types abc *} {bad argument to "-types": abc} {TCL ARGUMENT BAD}

    option -nocomplain {
        type flag
        summary {Gives an empty list when no pattern matches.}
        description {With no match, `glob` gives an empty list in place of an error. In Tcl 9.1 this is the default, so the option has no effect there.}
        example {glob -nocomplain *.none} {}
        noerrors {A flag has no value to check.}
    }
    option -directory {
        value DIR
        type path
        summary {Matches the patterns in DIR.}
        description {Each PATTERN starts in DIR in place of the working folder, and each match starts with DIR. A DIR that does not exist has no match.}
        example {lsort [glob -directory src *]} src/x.tcl
        example {glob -nocomplain -directory nodir *} {}
        error {glob -directory} {missing argument to "-directory"} {TCL ARGUMENT MISSING}
    }
    option -path {
        value PREFIX
        type path
        summary {Puts PREFIX before each pattern.}
        description {Matches the text of PREFIX followed by each PATTERN, so PREFIX can end in the start of a name: `-path src/x *` matches the names of src that start with x. PREFIX is plain text: its `*`, `[`, and braces match only themselves.}
        example {lsort [glob -path src/ *]} src/x.tcl
        example {lsort [glob -path src/x *]} src/x.tcl
        error {glob -path} {missing argument to "-path"} {TCL ARGUMENT MISSING}
    }
    option -tails {
        type flag
        summary {Gives the names without the folder of -directory or -path.}
        description {With `-directory` or `-path`, each match loses the start that the option gave it, so the result is relative to that folder.}
        example {lsort [glob -directory src -tails *]} x.tcl
        example {lsort [glob -path src/ -tails *]} x.tcl
        noerrors {A flag has no value to check.}
    }
    option -types {
        value TYPES
        type list
        summary {Matches only the files of some types.}
        description {TYPES is a list of types and properties. The types are `b`, `c`, `d`, `f`, `l`, `p`, and `s` (block device, character device, folder, plain file, link, pipe, and socket), and a file of any of them matches. The properties are `r`, `w`, `x`, `readonly`, and `hidden`, and a file must have each of them. A word of four characters, or `{macintosh type CODE}`, is a type of the Mac, and `{macintosh creator CODE}` is a creator: on macOS a file matches when its Finder codes are those, and one type and one creator can go together; a folder never matches. On another host no file has one. On macOS `hidden` also matches a file with the flag UF_HIDDEN.}
        example {lsort [glob -types d *]} src
        example {lsort [glob -types f *]} {a.tcl b.tcl c.txt}
        example {lsort [glob -types {d f} *]} {a.tcl b.tcl c.txt src}
        error {glob -types} {missing argument to "-types"} {TCL ARGUMENT MISSING}
    }
}
