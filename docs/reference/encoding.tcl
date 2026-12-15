# The command reference: encoding. The format is in
# docs/dev/reference-format.md.

command encoding {
    area strings
    since 1.0.0-beta.1
    synopsis {encoding SUBCOMMAND ?ARG ...?}
    summary {Changes text to the bytes of a character encoding and back.}
    description {
        The commands that change text to bytes and bytes to text. A string of ztcl is Unicode text, stored as UTF-8. A byte string is a string where each character is below U+0100 and stands for one byte, the form of `binary` and of a channel with `-translation binary`.

        The encodings with no table are in the binary: `utf-8`, `iso8859-1`, `ascii`, `identity`, and the forms of Unicode: `utf-16`, `utf-32`, and `ucs-2`, each with `le` and `be` forms (with no suffix, little endian), and `cesu-8`. `unicode` is `utf-16`. As in each tclsh, Tcl 8.6 has `identity` and of the forms of Unicode only `unicode`, and Tcl 9.1 has no `identity`; the table `cp165` is of Tcl 9.1 only. `binary` is a name of `iso8859-1`. Each other encoding, such as `shiftjis` or `cp1252`, has a table: an encoding file of Tcl, such as `koi8-r.enc`, in a folder of `encoding dirs`, or else the table of the build. The build has the tables of the encoding files of Tcl 9.1.0, as tclsh has them in its library, so the encodings of tclsh work with no file. ztcl reads a table at the first use of its encoding. The WebAssembly libraries have no tables by default, as they would add about 416 KB to a web page; `-Denc-tables=true` puts them in. A build with no tables, or with `-Denc-tables=false`, needs the file of each of these encodings.

        `encoding` is part of the capability channels: an interpreter with no channels has no `encoding` command. The first argument names the subcommand, and a unique prefix of its name is enough.

        In Tcl 9.1 a byte or a character that the encoding cannot convert is an error by default, and the options `-profile` and `-failindex` change that. In Tcl 8.6 it becomes `?` or the byte as a character, and the subcommands have no options.
    }
    returns {The result of the subcommand.}
    capability channels
    flags {--allow channels}
    see {binary {string length} chan fconfigure}
    release {Tcl 9.1 has `encoding profiles`, `encoding user`, and the options `-profile` and `-failindex` of `convertto` and `convertfrom`.}
    release {In Tcl 9.1 a bad byte or a character that the encoding has no code for is an error, the profile `strict`. Tcl 8.6 has the behavior of the profile `tcl8`.}
    example {string length [encoding convertto utf-8 é]} 2
    example {binary encode hex [encoding convertto utf-8 é]} c3a9
    example {encoding convertfrom utf-8 [binary decode hex c3a9]} é
    example {encoding system} utf-8
    error {encoding bogus} {unknown or ambiguous subcommand "bogus": must be convertfrom, convertto, dirs, names, profiles, system, or user} {TCL LOOKUP SUBCOMMAND bogus} -tcl 9.1
    error {encoding bogus} {unknown or ambiguous subcommand "bogus": must be convertfrom, convertto, dirs, names, or system} {TCL LOOKUP SUBCOMMAND bogus} -tcl 8.6
    error {encoding} {wrong # args: should be "encoding subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand convertto {
        synopsis {encoding convertto ?-profile PROFILE? ?-failindex VAR? ENCODING STRING}
        synopsis {encoding convertto STRING}
        summary {Gives the bytes of a string in an encoding, as a byte string.}
        description {
            Converts the text STRING to its bytes in ENCODING, and gives them as a byte string: one character below U+0100 for each byte. With one argument, ENCODING is the encoding of `encoding system`, so `encoding convertto utf-8` gives the bytes of the text `utf-8`.

            A character that ENCODING has no code for is an error in Tcl 9.1, with the index of the character in the message and in the error code. The profile `replace` and the profile `tcl8` put a `?` in its place, and `-failindex` gives the bytes before it. In Tcl 8.6 it becomes `?`.
        }
        returns {A byte string.}
        see {{encoding convertfrom} {binary encode}}
        argument ENCODING {
            type {encoding name}
            default {the system encoding}
            optional
            summary {The encoding of the bytes, a name of `encoding names`.}
        }
        argument STRING {
            type string
            summary {The text to convert.}
        }
        example {binary encode hex [encoding convertto iso8859-1 é]} e9
        example {binary encode hex [encoding convertto unicode é]} e900
        example {binary encode hex [encoding convertto utf-16be "A\U0001F600"]} 0041d83dde00 -tcl 9.1 -note {A character above U+FFFF has two code units, a surrogate pair.}
        example {binary encode hex [encoding convertto é]} c3a9 -note {With one argument, the encoding is the system encoding, utf-8.}
        example {binary encode hex [encoding convertto ascii é]} 3f -tcl 8.6
        error {encoding convertto ascii é} {unexpected character at index 0: 'U+0000E9'} {TCL ENCODING ILLEGALSEQUENCE 0} -tcl 9.1
        error {encoding convertto bogus abc} {unknown encoding "bogus"} {TCL LOOKUP ENCODING bogus}
        error {encoding convertto} {wrong # args: should be "encoding convertto ?-profile profile? ?-failindex var? encoding data" or "encoding convertto data"} {TCL WRONGARGS} -tcl 9.1
        error {encoding convertto} {wrong # args: should be "encoding convertto ?encoding? data"} {TCL WRONGARGS} -tcl 8.6
        option -profile {
            value PROFILE
            type {profile name}
            default strict
            values {replace strict tcl8}
            tcl 9.1
            summary {Sets what a character with no code in ENCODING gives.}
            description {With `strict`, a character with no code is an error. With `replace` and with `tcl8`, it gives the byte of `?`.}
            example {binary encode hex [encoding convertto -profile replace iso8859-1 a€]} 613f
            example {binary encode hex [encoding convertto -profile tcl8 ascii aé]} 613f
            error {encoding convertto -profile strict iso8859-1 €} {unexpected character at index 0: 'U+0020AC'} {TCL ENCODING ILLEGALSEQUENCE 0}
            error {encoding convertto -profile bogus utf-8 a} {bad profile name "bogus": must be replace, strict, or tcl8} {TCL ENCODING PROFILE bogus}
        }
        option -failindex {
            value VAR
            type {variable name}
            tcl 9.1
            summary {Gives the bytes before the first character with no code, and puts its index in a variable.}
            description {With `-failindex`, a character with no code is no error: the result is the bytes of the characters before it, and VAR gets its index in STRING. When each character converts, VAR gets -1.}
            example {encoding convertto -failindex j iso8859-1 a€b} a
            example {encoding convertto -failindex j iso8859-1 a€b; set j} 1
            example {encoding convertto -failindex j iso8859-1 ab; set j} -1
            error {encoding convertto -nocomplain utf-8 a} {bad option "-nocomplain": must be -profile or -failindex} {TCL LOOKUP INDEX option -nocomplain}
        }
    }

    subcommand convertfrom {
        synopsis {encoding convertfrom ?-profile PROFILE? ?-failindex VAR? ENCODING BYTES}
        synopsis {encoding convertfrom BYTES}
        summary {Gives the text of the bytes of a byte string in an encoding.}
        description {
            Reads BYTES, a byte string, as bytes in ENCODING, and gives the text. With one argument, ENCODING is the encoding of `encoding system`.

            A byte or a sequence of bytes that is not valid in ENCODING is an error in Tcl 9.1, with the index of the first bad byte in the message and in the error code. The profile `replace` gives U+FFFD in its place, the profile `tcl8` gives each bad byte as the character of the same code, and `-failindex` gives the text before it. In Tcl 8.6 a bad byte gives the character of the same code.

            A character of BYTES at U+0100 or above is no byte, and ztcl reads the low 8 bits of its code.
        }
        returns {The text.}
        see {{encoding convertto} {binary decode}}
        argument ENCODING {
            type {encoding name}
            default {the system encoding}
            optional
            summary {The encoding of the bytes, a name of `encoding names`.}
        }
        argument BYTES {
            type {byte string}
            summary {The bytes to read.}
        }
        example {encoding convertfrom utf-8 [binary decode hex c3a9]} é
        example {encoding convertfrom iso8859-1 \xe9} é
        example {encoding convertfrom unicode [binary decode hex e900]} é
        example {encoding convertfrom utf-8 \xff} ÿ -tcl 8.6
        error {encoding convertfrom utf-8 \xff} {unexpected byte sequence starting at index 0: '\xFF'} {TCL ENCODING ILLEGALSEQUENCE 0} -tcl 9.1
        error {encoding convertfrom utf-8 é} {unexpected byte sequence starting at index 0: '\xE9'} {TCL ENCODING ILLEGALSEQUENCE 0} -tcl 9.1 -note {The text é is the byte E9. That byte alone is not valid UTF-8.}
        error {encoding convertfrom bogus abc} {unknown encoding "bogus"} {TCL LOOKUP ENCODING bogus}
        option -profile {
            value PROFILE
            type {profile name}
            default strict
            values {replace strict tcl8}
            tcl 9.1
            summary {Sets what a byte that is not valid in ENCODING gives.}
            description {With `strict`, a bad byte is an error. With `replace`, it gives U+FFFD. With `tcl8`, it gives the character of the same code, as Tcl 8.6 does.}
            example {encoding convertfrom -profile replace utf-8 a\xffb} a�b
            example {encoding convertfrom -profile tcl8 utf-8 \xff} ÿ
            error {encoding convertfrom -profile strict utf-8 [binary decode hex c0]} {unexpected byte sequence starting at index 0: '\xC0'} {TCL ENCODING ILLEGALSEQUENCE 0}
            error {encoding convertfrom -profile bogus utf-8 a} {bad profile name "bogus": must be replace, strict, or tcl8} {TCL ENCODING PROFILE bogus}
        }
        option -failindex {
            value VAR
            type {variable name}
            tcl 9.1
            summary {Gives the text before the first bad byte, and puts its index in a variable.}
            description {With `-failindex`, a bad byte is no error: the result is the text of the bytes before it, and VAR gets its index in BYTES. When each byte is valid, VAR gets -1. With `-profile replace` no byte fails, so VAR gets -1.}
            example {encoding convertfrom -failindex i utf-8 a\xffb} a
            example {encoding convertfrom -failindex i utf-8 a\xffb; set i} 1
            example {encoding convertfrom -failindex i utf-8 ab; set i} -1
            error {encoding convertfrom -bogus x utf-8 a} {bad option "-bogus": must be -profile or -failindex} {TCL LOOKUP INDEX option -bogus}
        }
    }

    subcommand names {
        synopsis {encoding names}
        summary {Gives the names of the encodings.}
        description {
            Gives the names of the encodings with no table, the name of each `.enc` file of the folders of `encoding dirs`, with no `.enc`, and the name of each table of the build. The order of the list is not set: sort it for a stable order.
        }
        returns {A list of encoding names.}
        flags {--allow file,channels}
        see {{encoding dirs} {encoding system}}
        example {expr {"shiftjis" in [encoding names]}} {1}
        example {file mkdir enc
close [open enc/mine.enc w]
encoding dirs [list [file join [pwd] enc]]
expr {"mine" in [encoding names]}} {1} -note {An empty file mine.enc in a folder of encoding dirs adds the name mine.}
        error {encoding names x} {wrong # args: should be "encoding names"} {TCL WRONGARGS}
    }

    subcommand dirs {
        synopsis {encoding dirs ?DIRLIST?}
        summary {Gives or sets the folders of the encoding files.}
        description {
            With no argument, gives the list of folders where ztcl looks for an encoding file, `NAME.enc`. With DIRLIST, sets that list and gives an empty string.

            Before a script sets the list, it is the folder `encoding` of `$tcl_library` when that variable exists, and empty when it does not. The `ztcl` program sets no `tcl_library`, so the list starts empty. A file is read through the file layer of the interpreter, so a path must be inside the root folder of the embedder.

            The file has the format of the encoding files of Tcl: a type line of `S`, `D`, `M`, or `E`, then the tables of the code pages in hexadecimal.
        }
        returns {The list of folders, or an empty string after a set.}
        see {{encoding names} {encoding convertfrom}}
        argument DIRLIST {
            type list
            optional
            summary {The new list of folders.}
        }
        example {encoding dirs} {}
        example {set tcl_library /opt/tcl; encoding dirs} /opt/tcl/encoding
        example {encoding dirs {/usr/share/tcl/encoding}; encoding dirs} /usr/share/tcl/encoding
        error "encoding dirs \"a \{b\"" "expected directory list but got \"a \{b\"" NONE
        error {encoding dirs a b} {wrong # args: should be "encoding dirs ?dirList?"} {TCL WRONGARGS}
    }

    subcommand system {
        synopsis {encoding system ?ENCODING?}
        summary {Gives or sets the system encoding.}
        description {
            With no argument, gives the name of the system encoding: the encoding of `convertto` and `convertfrom` with one argument. It is `utf-8` at the start. In tclsh mode with `env` on Linux and macOS, it comes from the locale of the host, as in tclsh: the first of `LC_ALL`, `LC_CTYPE`, and `LANG` that is set, such as `utf-8` for `en_US.UTF-8`, `euc-jp` for `ja_JP.eucJP`, and `iso8859-1` for `C` or for no locale. A new file channel takes the system encoding.

            With ENCODING, sets the system encoding and gives an empty string. ENCODING must be a known encoding.
        }
        returns {The name of the system encoding, or an empty string after a set.}
        see {{encoding user} {encoding names} fconfigure}
        argument ENCODING {
            type {encoding name}
            optional
            summary {The new system encoding.}
        }
        example {encoding system} utf-8
        example {encoding system iso8859-1; encoding system} iso8859-1
        error {encoding system bogus} {unknown encoding "bogus"} {TCL LOOKUP ENCODING bogus}
        error {encoding system a b} {wrong # args: should be "encoding system ?encoding?"} {TCL WRONGARGS}
    }

    subcommand profiles {
        synopsis {encoding profiles}
        summary {Gives the names of the profiles of the options -profile.}
        description {
            Gives the profiles that `-profile` of `convertto`, `convertfrom`, and `fconfigure` accepts: `replace`, `strict`, and `tcl8`.
        }
        returns {A list of profile names.}
        tcl 9.1
        see {{encoding convertfrom} {encoding convertto}}
        example {encoding profiles} {replace strict tcl8}
        error {encoding profiles x} {wrong # args: should be "encoding profiles"} {TCL WRONGARGS}
    }

    subcommand user {
        synopsis {encoding user}
        summary {Gives the encoding of the user.}
        description {
            Gives the encoding of the locale of the user. In ztcl it is `utf-8`.
        }
        returns {An encoding name.}
        tcl 9.1
        see {{encoding system}}
        example {encoding user} utf-8
        error {encoding user x} {wrong # args: should be "encoding user "} {TCL WRONGARGS}
    }
}
