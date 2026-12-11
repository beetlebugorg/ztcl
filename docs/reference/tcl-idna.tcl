# The command reference: tcl::idna. The format is in
# docs/dev/reference-format.md.

command tcl::idna {
    area strings
    since 1.0.0-beta.18
    capability package
    flags {--allow package}
    tcl 9.1
    setup {
        package require tcl::idna
    }
    synopsis {tcl::idna encode HOSTNAME}
    synopsis {tcl::idna decode HOSTNAME}
    synopsis {tcl::idna puny encode STRING ?CASE?}
    synopsis {tcl::idna puny decode STRING ?CASE?}
    synopsis {tcl::idna version}
    summary {Converts host names to and from the ASCII form of IDNA, with Punycode.}
    description {
        The package `tcl::idna` 1.0.1 is in Tcl 9.1 only. `package require tcl::idna` loads it, so the command needs the capability `package`. The dots of a host name also include the characters U+3002, U+FF0E, and U+FF61.

        `encode` changes each part of a host name that has a non-ASCII character to `xn--` and its Punycode (RFC 3492). `decode` does the reverse. `puny encode` and `puny decode` convert one string with no `xn--` prefix. With a true CASE, the last letters of the Punycode of `puny encode` are capitals. `version` gives the version of the package.
    }
    returns {A string, or the version.}
    see {http}
    difference {Tcl 8.6 has no package `tcl::idna`.}
    names {tcl::idna::encode tcl::idna::decode tcl::idna::puny tcl::idna::version}
    example {tcl::idna encode café.example} xn--caf-dma.example
    error {tcl::idna} {wrong # args: should be "tcl::idna subcommand ?arg ...?"} {TCL WRONGARGS}
    subcommand encode {
        synopsis {tcl::idna encode HOSTNAME}
        summary {Gives the ASCII form of a host name.}
        description {A part with only letters, digits, and hyphens stays as it is. A part with other characters of U+00A1 and above becomes `xn--` and its Punycode. A part of more than 63 characters after the change is an error with the code `IDNA OVERLONG_PART`. A character of ASCII that is not a letter, a digit, or a hyphen is an error with the code `IDNA INVALID_NAME_CHARACTER`.}
        returns {The host name in ASCII.}
        see {{tcl::idna decode}}
        tcl 9.1
        argument HOSTNAME {
            type string
            summary {The host name, with the parts divided by dots.}
        }
        example {tcl::idna encode bücher.example} xn--bcher-kva.example
        example {tcl::idna encode example.org} example.org
        error {tcl::idna encode a<b} {bad character "<" in DNS name} {IDNA INVALID_NAME_CHARACTER <}
        error {tcl::idna encode} {wrong # args: should be "tcl::idna encode hostname"} {TCL WRONGARGS}
    }
    subcommand decode {
        synopsis {tcl::idna decode HOSTNAME}
        summary {Gives the Unicode form of a host name.}
        description {A part that starts with `xn--`, in any case, is decoded from Punycode. The other parts stay as they are.}
        returns {The host name in Unicode.}
        see {{tcl::idna encode}}
        tcl 9.1
        argument HOSTNAME {
            type string
            summary {The host name, with the parts divided by dots.}
        }
        example {tcl::idna decode xn--bcher-kva.example} bücher.example
        error {tcl::idna decode} {wrong # args: should be "tcl::idna decode hostname"} {TCL WRONGARGS}
    }
    subcommand puny {
        synopsis {tcl::idna puny encode STRING ?CASE?}
        synopsis {tcl::idna puny decode STRING ?CASE?}
        summary {Converts one string to and from Punycode.}
        description {`puny encode` gives the Punycode of STRING with no `xn--` prefix. `puny decode` reverses it. CASE is a boolean: with a true value the letters of the Punycode are capitals, and with a false value they are small letters. A CASE that is not a boolean is an error.}
        returns {A string.}
        see {{tcl::idna encode}}
        tcl 9.1
        argument STRING {
            type string
            summary {The text to convert.}
        }
        example {tcl::idna puny encode bücher} bcher-kva
        example {tcl::idna puny decode bcher-kva} bücher
        example {tcl::idna puny encode abc} abc-
        error {tcl::idna puny bogus} {unknown or ambiguous subcommand "bogus": must be decode, or encode} {TCL LOOKUP SUBCOMMAND bogus}
    }
    subcommand version {
        synopsis {tcl::idna version}
        summary {Gives the version of the package.}
        description {Gives the version of the loaded package `tcl::idna`.}
        returns {A version number.}
        tcl 9.1
        example {tcl::idna version} 1.0.1
        error {tcl::idna version x} {wrong # args: should be "tcl::idna version"} {TCL WRONGARGS}
    }
}
