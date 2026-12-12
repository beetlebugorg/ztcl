# The command reference: tcl::unsupported::clock::configure. The format is
# in docs/dev/reference-format.md.

command tcl::unsupported::clock::configure {
    area time
    since 1.0.0-beta.19
    tcl 9.1
    capability clock
    flags {--allow clock}
    synopsis {tcl::unsupported::clock::configure ?OPTION ?VALUE?? ...}
    summary {Gives and sets the settings of `clock scan`.}
    description {
        Each OPTION with a VALUE sets the setting, and an OPTION at the end with no VALUE gives it. The result is the value of the last OPTION, or an empty string with no OPTION. An option can be a unique prefix, such as `-valid`.

        `-validate` is the default of `-validate` of `clock scan`. `-min-year` and `-max-year` are the range of a valid year of a scanned text, and a year outside it is the error `invalid year` of a scan with validation. A year of two digits below `-century-switch` is in the century `-year-century`, and the other ones in the century before it. `-max-jdn` gives the largest Julian day. `-default-locale`, `-current-locale`, `-setup-tz`, and `-system-tz` are kept for the scripts of Tcl. `-clear` takes no value and empties the caches.

        The command is in the namespace `tcl::unsupported` because Tcl does not promise to keep it. It is in Tcl 9.1 only.
    }
    returns {The value of the last option.}
    see {{clock scan}}
    example {tcl::unsupported::clock::configure -century-switch} 38
    example {tcl::unsupported::clock::configure -valid} 1
    example {
        tcl::unsupported::clock::configure -max-year 2100
        set r [catch {clock scan 2200-01-01 -format %Y-%m-%d -gmt 1} m]
        tcl::unsupported::clock::configure -max-year 2147483647
        list $r $m
    } {1 {unable to convert input string: invalid year}}
    example {
        tcl::unsupported::clock::configure -century-switch 50 -year-century 1900
        set y [clock format [clock scan 49-01-01 -format %y-%m-%d -gmt 1] -format %Y -gmt 1]
        tcl::unsupported::clock::configure -century-switch 38 -year-century 2000
        set y
    } 1949
    error {tcl::unsupported::clock::configure -bogus} {bad option "-bogus": must be -default-locale, -clear, -current-locale, -year-century, -century-switch, -min-year, -max-year, -max-jdn, -validate, -setup-tz, or -system-tz} {CLOCK badOption -bogus}
    error {tcl::unsupported::clock::configure -min-year x} {expected integer but got "x"} {TCL VALUE NUMBER}
}
