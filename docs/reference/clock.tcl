# The command reference: clock. The format is in
# docs/dev/reference-format.md.

command clock {
    area time
    since 1.0.0-beta.1
    capability clock
    flags {--allow clock}
    synopsis {clock SUBCOMMAND ?ARG ...?}
    summary {Gives the time, and converts a time between seconds and text.}
    description {
        The time. `clock seconds` gives the seconds since 1970-01-01 00:00:00 UTC, the epoch. `format` makes text of a count of seconds, `scan` reads a count of seconds from text, and `add` adds days, months, and other units to a count of seconds.

        The command exists with the capability `clock`, which is on by default. `ztcl --deny clock` and `Interp.deny` turn it off: then scripts read no time and stay deterministic. The time comes from the embedder, and so does the data of a named zone. The conversions between seconds and dates do not read the host, so `clock format` and `clock scan` with `-gmt 1` or a zone rule give the same result on each host.

        A time zone is one of these:

        - `:UTC`, `UTC`, or `GMT`: the zone of the epoch, with no offset.
        - An offset such as `+0100`, `-05:00`, or `+01:00:30`.
        - A POSIX rule such as `EST5` or `EST5EDT,M3.2.0,M11.1.0`, with the changes to daylight time. A change can also be a day of the year: `J60` counts from 1 and skips February 29, and `59` counts from 0.
        - A name such as `:America/New_York`, from the zone data of the host. A host with no such data gives the error `time zone ... not found`.
        - `:localtime` or an empty string: the local zone.

        With no `-gmt` and no `-timezone`, a subcommand uses the local zone, as tclsh does: `env(TCL_TZ)`, then `env(TZ)`, when the array `env` has one, and else the zone of the system from the embedder. With no zone of the system, the local zone is UTC. Each example of this reference names its zone, so it gives the same result on each host.

        A date before the change to the Gregorian calendar, 1582-10-15 in the root locale, is a date of the Julian calendar. The names of months and days, and the other texts of the formats, come from the message catalog of `msgcat` in the namespace `::tcl::clock`.

        The name of a subcommand can be a unique prefix. The options of `format`, `scan`, and `add` can be a unique prefix too, and each option can come more than once: the last one counts.
    }
    returns {The result of the subcommand.}
    see {msgcat after}
    release {In Tcl 9.1 `clock scan` has `-validate`, on by default: a field out of its range, such as a day 30 of February, is an error. In Tcl 8.6 such a field rolls over into the next month.}
    release {In Tcl 9.1 the list of options of an error of a bad option has a comma before `or`.}
    example {clock format 0 -format %Y-%m-%d -gmt 1} 1970-01-01
    example {clock scan 1970-01-02 -format %Y-%m-%d -gmt 1} 86400
    example {clock format [clock add 0 1 month -gmt 1] -format %Y-%m-%d -gmt 1} 1970-02-01
    example {string is entier [clock seconds]} 1
    example {clock form 0 -f %Y -g 1} 1970 -note {A unique prefix of a subcommand or of an option is the subcommand or the option.}
    error {clock bogus} {unknown or ambiguous subcommand "bogus": must be add, clicks, format, microseconds, milliseconds, scan, or seconds} {TCL LOOKUP INDEX subcommand} -tcl 8.6
    error {clock bogus} {unknown or ambiguous subcommand "bogus": must be add, clicks, format, microseconds, milliseconds, monotonic, scan, or seconds} {TCL LOOKUP INDEX subcommand} -tcl 9.1
    error {clock s} {unknown or ambiguous subcommand "s": must be add, clicks, format, microseconds, milliseconds, scan, or seconds} {TCL LOOKUP INDEX subcommand} -note {The prefix s matches two subcommands.} -tcl 8.6
    error {clock s} {unknown or ambiguous subcommand "s": must be add, clicks, format, microseconds, milliseconds, monotonic, scan, or seconds} {TCL LOOKUP INDEX subcommand} -note {The prefix s matches two subcommands.} -tcl 9.1
    error {clock} {wrong # args: should be "clock subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand seconds {
        synopsis {clock seconds}
        summary {Gives the count of seconds since the epoch.}
        description {Gives the count of whole seconds since 1970-01-01 00:00:00 UTC, from the clock of the embedder. A time before the epoch is a negative count. The result is the same in each zone.}
        returns {An integer.}
        see {{clock milliseconds} {clock format}}
        example {string is entier [clock seconds]} 1
        example {expr {[clock seconds] > 1700000000}} 1 -note {1700000000 is a time of November 2023.}
        error {clock seconds x} {wrong # args: should be "clock seconds"} NONE
    }

    subcommand milliseconds {
        synopsis {clock milliseconds}
        summary {Gives the count of milliseconds since the epoch.}
        description {Gives the count of whole milliseconds since 1970-01-01 00:00:00 UTC. A division by 1000 gives the seconds of `clock seconds`.}
        returns {An integer.}
        see {{clock seconds} {clock microseconds} {clock clicks}}
        example {string is entier [clock milliseconds]} 1
        example {expr {[clock milliseconds] / 1000 - [clock seconds] <= 1}} 1
        error {clock milliseconds x} {wrong # args: should be "clock milliseconds"} NONE
    }

    subcommand monotonic {
        since 1.0.0-beta.18
        synopsis {clock monotonic}
        summary {Gives the count of microseconds of a clock that never goes back.}
        description {Gives the time of the monotonic clock of the system in microseconds. The start of the count is not fixed, so only the difference of two values has a meaning. A change of the time of the system does not change it.}
        returns {An integer.}
        tcl 9.1
        see {{clock microseconds} {clock clicks}}
        example {string is entier [clock monotonic]} 1
        example {set a [clock monotonic]; expr {[clock monotonic] >= $a}} 1
        error {clock monotonic x} {wrong # args: should be "clock monotonic"} {TCL WRONGARGS}
    }

    subcommand microseconds {
        synopsis {clock microseconds}
        summary {Gives the count of microseconds since the epoch.}
        description {Gives the count of whole microseconds since 1970-01-01 00:00:00 UTC. The embedder gives the time in microseconds, so this is the finest unit of `clock`.}
        returns {An integer.}
        see {{clock milliseconds} {clock clicks}}
        example {string is entier [clock microseconds]} 1
        example {expr {[clock microseconds] / 1000 - [clock milliseconds] <= 1}} 1
        error {clock microseconds x} {wrong # args: should be "clock microseconds"} NONE
    }

    subcommand clicks {
        synopsis {clock clicks ?-milliseconds|-microseconds?}
        summary {Gives a counter for the measure of a span of time.}
        description {
            Gives a count that goes up with the time, for the measure of the time between two calls. With no option, ztcl counts microseconds since the epoch, the same count as `clock microseconds`. In Tcl the unit of a count with no option depends on the platform, so a script for each platform uses an option.

            A unique prefix of an option is the option.
        }
        returns {An integer.}
        see {{clock microseconds} {clock milliseconds}}
        option -milliseconds {
            type flag
            summary {Counts milliseconds.}
            description {Gives the count of milliseconds since the epoch, as `clock milliseconds` does.}
            example {expr {abs([clock clicks -milliseconds] - [clock milliseconds]) < 1000}} 1
            example {string is entier [clock clicks -milli]} 1
            error {clock clicks -microseconds -milliseconds} {wrong # args: should be "clock clicks ?-switch?"} {TCL WRONGARGS}
        }
        option -microseconds {
            type flag
            summary {Counts microseconds.}
            description {Gives the count of microseconds since the epoch, as `clock microseconds` does.}
            example {expr {abs([clock clicks -microseconds] - [clock microseconds]) < 1000000}} 1
            error {clock clicks -bogus} {bad option "-bogus": must be -milliseconds or -microseconds} {TCL LOOKUP INDEX option -bogus}
        }
        example {set t [clock clicks]; expr {[clock clicks] >= $t}} 1
        example {expr {abs([clock clicks] - [clock microseconds]) < 1000000}} 1
        error {clock clicks -bogus} {bad option "-bogus": must be -milliseconds or -microseconds} {TCL LOOKUP INDEX option -bogus}
        error {clock clicks a b} {wrong # args: should be "clock clicks ?-switch?"} {TCL WRONGARGS}
    }

    subcommand format {
        synopsis {clock format SECONDS ?-format FORMAT? ?-gmt BOOLEAN? ?-timezone ZONE? ?-locale LOCALE?}
        summary {Gives a time as text.}
        description {
            Gives the time SECONDS as text, in the zone of `-gmt` or `-timezone`, or in the local zone. Each `%` field of FORMAT is a part of the time, and each other character is itself. With no `-format`, the format is `%a %b %d %H:%M:%S %Z %Y`.

            The fields:

            - `%Y` the year, `%C` the century, `%y` the year in the century, `%m` the month 01 to 12, `%N` the month with a space in place of a leading 0.
            - `%d` the day of the month, `%e` the day with a space in place of a leading 0, `%j` the day of the year 001 to 366, `%J` the Julian day number.
            - `%H` the hour 00 to 23, `%k` the hour with a space, `%I` the hour 01 to 12, `%l` that hour with a space, `%M` the minutes, `%S` the seconds, `%s` the count of seconds of the epoch.
            - `%p` AM or PM, `%P` am or pm, from the catalog of the locale.
            - `%a` and `%A` the short and the full name of the day, `%b` (also `%h`) and `%B` the short and the full name of the month.
            - `%u` the day of the week from 1 (Monday) to 7, `%w` the day from 0 (Sunday) to 6, `%U` and `%W` the week of the year from a Sunday and from a Monday, `%V` the week of the ISO 8601 year, `%G` and `%g` that ISO year with four and with two digits.
            - `%z` the offset of the zone such as `-0500`, `%Z` the name or the offset of the zone.
            - `%D` is `%m/%d/%Y`, `%T` is `%H:%M:%S`, `%R` is `%H:%M`, `%r` is `%I:%M:%S %P`, `%c`, `%x`, and `%X` are the date and the time of the locale, and `%+` is `%a %b %e %H:%M:%S %Z %Y`.
            - `%E` before `C`, `y`, `Y`, `c`, `x`, or `X` gives the form of the era of the locale, and `%EE` is the era: `C.E.` or `B.C.E.` in the root locale. `%O` before a number field gives the numerals of the locale.
            - `%n` is a newline, `%t` a tab, and `%%` a `%`.

            A field that is not in this list stays in the text as it is.
        }
        returns {The text.}
        see {{clock scan} {clock add} format}
        argument SECONDS {
            type integer
            summary {The count of seconds since the epoch, negative for a time before it.}
        }
        example {clock format 0 -gmt 1} {Thu Jan 01 00:00:00 GMT 1970}
        example {clock format 1700000000 -format {%Y-%m-%dT%H:%M:%SZ} -gmt 1} 2023-11-14T22:13:20Z
        example {clock format 86399 -format {%H %I %p %M %S %u %w %j} -gmt 1} {23 11 PM 59 59 4 4 001}
        example {clock format 0 -format {%a %A %b %B %e} -gmt 1} {Thu Thursday Jan January  1}
        example {clock format -1 -format {%Y-%m-%d %T} -gmt 1} {1969-12-31 23:59:59}
        example {clock format -12219292801 -format %Y-%m-%d -gmt 1} 1582-10-04 -note {The day before 1582-10-15 is a day of the Julian calendar.}
        example {clock format 0 -format {%J %V %G %Q} -gmt 1} {2440588 01 1970 Stardate 24000.0} -note {%Q gives the stardate, as in Tcl.}
        error {clock format abc} {expected integer but got "abc"} {TCL VALUE INTEGER} -tcl 8.6
        error {clock format abc} {bad seconds "abc": must be now or integer} {CLOCK badOption abc} -tcl 9.1
        error {clock format 1.5 -gmt 1} {expected integer but got "1.5"} {TCL VALUE INTEGER} -tcl 8.6
        error {clock format 1.5 -gmt 1} {bad seconds "1.5": must be now or integer} {CLOCK badOption 1.5} -tcl 9.1
        error {clock format} {wrong # args: should be "clock format clockval ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?"} {CLOCK wrongNumArgs} -tcl 8.6
        error {clock format} {wrong # args: should be "clock format clockval|now ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?"} {CLOCK wrongNumArgs} -tcl 9.1
        error {clock format 0 -bogus 1} {bad option "-bogus": must be -format, -gmt, -locale, or -timezone} {CLOCK badOption -bogus}
        option -format {
            value FORMAT
            type {format text}
            default {%a %b %d %H:%M:%S %Z %Y}
            summary {Gives the text with a `%` field for each part of the time.}
            description {The fields are in the description of the subcommand. An empty FORMAT gives an empty string.}
            example {clock format 0 -format %D -gmt 1} 01/01/1970
            example {clock format 0 -format {%%Y is %Y} -gmt 1} {%Y is 1970}
            example {clock format 0 -format "" -gmt 1} {}
            error {clock format 0 -format} {wrong # args: should be "clock format clockval ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?"} {CLOCK wrongNumArgs} -tcl 8.6 -note {Each option needs a value.}
            error {clock format 0 -format} {wrong # args: should be "clock format clockval|now ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?"} {CLOCK wrongNumArgs} -tcl 9.1
        }
        option -gmt {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, gives the time in UTC.}
            description {A true value is the same as `-timezone :GMT`, and `%Z` gives `GMT`. A false value uses the local zone. The option cannot go with `-timezone`.}
            example {clock format 0 -format {%H:%M %Z} -gmt 1} {00:00 GMT}
            example {clock format 0 -format %Y -gmt yes} 1970
            error {clock format 0 -gmt maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
            error {clock format 0 -gmt 1 -timezone :UTC} {cannot use -gmt and -timezone in same call} {CLOCK gmtWithTimezone}
        }
        option -timezone {
            value ZONE
            type {time zone}
            summary {Gives the time in a zone.}
            description {ZONE is one of the forms of a zone in the description of the command: `:UTC`, an offset, a POSIX rule, a name of the zone data of the host, or `:localtime`. A rule with daylight time gives the offset of the date: EST in January and EDT in July. On Windows the `ztcl` program and libztcl have the IANA zone data in the build, as tclsh has data of its own, and a file of the folder of `TZDIR` comes first.}
            example {clock format 0 -format {%H:%M %Z} -timezone :UTC} {00:00 UTC}
            example {clock format 0 -format %H:%M%z -timezone -05:00} 19:00-0500
            example {clock format 0 -format {%H:%M %Z} -timezone EST5EDT,M3.2.0,M11.1.0} {19:00 EST}
            example {clock format 15552000 -format {%H:%M %Z %z} -timezone EST5EDT,M3.2.0,M11.1.0} {20:00 EDT -0400} -note {15552000 is a time of June 1970, in daylight time.}
            example {clock format 15552000 -format {%H:%M %Z} -timezone EST5EDT,J60,J300} {20:00 EDT}
            example {clock format 0 -format %Es -timezone CET-1} 3600 -tcl 9.1 -note {The seconds of the local time.}
            error {clock format 0x00F0000000000001 -gmt 1} {integer value too large to represent} {CLOCK badOption 0x00F0000000000001} -tcl 9.1
            error {clock format 0 -timezone bogus} {time zone "bogus" not found} {CLOCK badTimeZone bogus}
            error {clock format 0 -gmt 1 -timezone :UTC} {cannot use -gmt and -timezone in same call} {CLOCK gmtWithTimezone}
        }
        option -locale {
            value LOCALE
            type {locale name}
            default c
            summary {Gives the names of months and days, and the other texts, from the catalog of a locale.}
            description {
                The texts of the fields, such as the names of `%B` and the format of `%c`, come from the catalog of `msgcat` for LOCALE in the namespace `::tcl::clock`, and from its parent locales. `current` and `system` are the locale of `msgcat::mclocale`.

                ztcl has the texts of the root locale and the few texts of English that differ, such as AD and BC, built in. A locale with no catalog of its own, such as `fr`, gives the texts of the root locale, and no error. A script adds the texts of a locale with `msgcat::mcset`, as the example shows.
            }
            example {clock format 0 -format %B -gmt 1 -locale fr} January -note {fr has no catalog here.}
            example {
                namespace eval ::tcl::clock {
                    msgcat::mcset fr MONTHS_FULL {janvier février mars avril mai juin juillet août septembre octobre novembre décembre}
                }
                clock format 0 -format {%d %B %Y} -gmt 1 -locale fr
            } {01 janvier 1970}
            noerrors {Each LOCALE is valid: a locale with no catalog gives the texts of the root locale.}
        }
    }

    subcommand scan {
        synopsis {clock scan TEXT ?-format FORMAT? ?-gmt BOOLEAN? ?-timezone ZONE? ?-locale LOCALE? ?-base SECONDS? ?-validate BOOLEAN?}
        summary {Reads a time from text and gives its count of seconds.}
        description {
            Gives the count of seconds of the time of TEXT, in the zone of `-gmt` or `-timezone`, or in the local zone.

            With `-format`, TEXT must match FORMAT, with the fields of `clock format`. A space of FORMAT matches any run of white space, also none. A part of the date that FORMAT does not have comes from the time `-base`: with `%H:%M` only, the date is the date of `-base`. A format with a date and no time gives the start of the day.

            With no `-format`, the free form reads the grammar of `clock scan` of Tcl 8.6: dates such as `2024-03-01`, `01/02/1970`, `Jan 2, 1970`, `02 Jan 1970`, `19700102`, and `epoch`; times such as `12:00`, `1:00 pm`, `1970-01-02T03:04:05`, and a bare number such as `1230`; zones such as `GMT`, `CEST`, and `-0800`; weekdays such as `monday` and `2 monday`; `next june`; and the relative words `now`, `today`, `yesterday`, `tomorrow`, `+1 week`, `next month`, and `3 days ago` from the time `-base`. A text of the free form that it cannot read, or one with two dates, two times, two zones, or two weekdays, is the error `unable to convert date-time string`.

            With a `-format`, Tcl 8.6 makes the date of one group of fields and ignores the others: first `%s`, then `%J`, then a year with a month and a day or a day of the year, then an ISO year, week, and weekday, then the fields with no year, which take the year of `-base`. A year alone does not change the date, and a time needs its hour.

            In Tcl 9.1 each field must be in its range, such as a month from 1 to 12, unless `-validate 0`. In Tcl 8.6 a field out of its range rolls over: day 30 of February is a day of March.
        }
        returns {The count of seconds since the epoch.}
        see {{clock format} {clock add}}
        argument TEXT {
            type string
            summary {The text of the time.}
        }
        example {clock scan 1970-01-02 -format %Y-%m-%d -gmt 1} 86400
        example {clock scan "1970-01-02 03:04:05" -format {%Y-%m-%d %H:%M:%S} -timezone :UTC} 97445
        example {clock scan "Jan 15 2024" -format "%b %d %Y" -gmt 1} 1705276800
        example {clock scan "10:30 PM" -format "%I:%M %p" -base 0 -gmt 1} 81000
        example {clock scan 2024-03-01 -gmt 1} 1709251200 -note {The free form, with no -format.}
        example {clock scan "Sat, 01 Jan 2000 00:00:00" -gmt 1} 946684800
        example {clock scan "1970-02-30" -format %Y-%m-%d -gmt 1} 5184000 -tcl 8.6 -note {Day 30 of February rolls over to March 2.}
        error {clock scan "1970-02-30" -format %Y-%m-%d -gmt 1} {unable to convert input string: invalid day} {CLOCK invInpStr day} -tcl 9.1
        example {clock scan GMT+1000 -base 100000000 -gmt 1} 99964000 -tcl 9.1 -note {A zone with an offset right after it.}
        example {clock scan 199210232359 -gmt 1 -base 0} 719884740 -tcl 9.1 -note {12 digits are YYYYMMDDhhmm.}
        error {clock scan "bogus words" -gmt 1} {unable to convert date-time string "bogus words": syntax error (characters 0-4)} {TCL VALUE DATE PARSE} -tcl 9.1
        error {clock scan "bogus words" -gmt 1} {unable to convert date-time string "bogus words": syntax error (characters 0-4)} NONE -tcl 8.6 -note {The numbers are the columns of the first word that the grammar does not accept.}
        error {clock scan abc -format %Y -gmt 1} {input string does not match supplied format} {CLOCK badInputString}
        error {clock scan x -format %Q -gmt 1} {input string does not match supplied format} {CLOCK badInputString} -note {%Q reads a stardate.}
        error {clock scan} {wrong # args: should be "clock scan string ?-base seconds? ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?"} {CLOCK wrongNumArgs} -tcl 8.6
        error {clock scan} {wrong # args: should be "clock scan string ?-base seconds? ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE? ?-validate boolean?"} {CLOCK wrongNumArgs} -tcl 9.1
        error {clock scan 1970-01-02 -bogus 1} {bad option "-bogus": must be -base, -format, -gmt, -locale, -timezone or -validate} {CLOCK badOption -bogus} -tcl 9.1
        error {clock scan 1970-01-02 -bogus 1} {bad option "-bogus", must be -base, -format, -gmt, -locale or -timezone} {CLOCK badOption -bogus} -tcl 8.6
        option -format {
            value FORMAT
            type {format text}
            summary {Reads TEXT with the fields of a format.}
            description {Each field of FORMAT reads its part of the time, as `clock format` writes it: `%Y` reads a year, `%b` a short name of a month of the locale, `%s` a count of seconds, and `%J` a Julian day number. Each other character must be in TEXT. With no `-format`, `scan` reads the free form.}
            example {clock scan 15/01/2024 -format %d/%m/%Y -gmt 1} 1705276800
            example {clock scan 1700000000 -format %s} 1700000000
            example {clock scan 2440589 -format %J -gmt 1} 86400
            example {clock scan "  2024-01-01 " -format %Y-%m-%d -gmt 1} 1704067200 -note {White space at the ends matches.}
            error {clock scan 2024-01-15x -format %Y-%m-%d -gmt 1} {input string does not match supplied format} {CLOCK badInputString}
        }
        option -gmt {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, reads the time as a time of UTC.}
            description {A true value reads TEXT in UTC. A false value uses the local zone. The option cannot go with `-timezone`.}
            example {clock scan "1970-01-01 01:00" -format {%Y-%m-%d %H:%M} -gmt 1} 3600
            error {clock scan 1970-01-02 -format %Y-%m-%d -gmt 1 -timezone :UTC} {cannot use -gmt and -timezone in same call} {CLOCK gmtWithTimezone}
            error {clock scan 1970-01-02 -gmt maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        option -timezone {
            value ZONE
            type {time zone}
            summary {Reads the time as a time of a zone.}
            description {ZONE has the forms of `clock format -timezone`. The result is the count of seconds of that local time in ZONE.}
            example {clock scan "2024-01-15 10:00" -format "%Y-%m-%d %H:%M" -timezone +0100} 1705309200
            example {clock scan "1970-01-01 00:00" -format "%Y-%m-%d %H:%M" -timezone EST5} 18000
            error {clock scan 1970 -format %Y -timezone :Bogus/Zone} {time zone ":Bogus/Zone" not found} {CLOCK badTimeZone :Bogus/Zone}
        }
        option -locale {
            value LOCALE
            type {locale name}
            default c
            summary {Reads the names of months and days in the texts of a locale.}
            description {The names that `%b`, `%B`, `%a`, and `%A` match, and the other texts, come from the catalog of `msgcat` for LOCALE in the namespace `::tcl::clock`, as for `clock format -locale`.}
            example {clock scan "01 Jan 1970" -format "%d %b %Y" -locale en -gmt 1} 0
            example {
                namespace eval ::tcl::clock {
                    msgcat::mcset fr MONTHS_FULL {janvier février mars avril mai juin juillet août septembre octobre novembre décembre}
                }
                clock scan {01 janvier 1970} -format {%d %B %Y} -locale fr -gmt 1
            } 0
            noerrors {Each LOCALE is valid: a locale with no catalog has the texts of the root locale.}
        }
        option -base {
            value SECONDS
            type integer
            default {the time of clock seconds}
            summary {Gives the time for the parts of the date that TEXT does not have.}
            description {A format with no date, or a free form with only a time or with a relative word, gets the date from SECONDS. With no `-base`, the date is the date of now.}
            example {clock scan 12:00 -base 0 -gmt 1} 43200
            example {clock scan 03 -format %H -base 86400 -gmt 1} 97200
            example {clock scan tomorrow -base 0 -gmt 1} 86400
            example {clock scan "3 days ago" -base 864000 -gmt 1} 604800
            error {clock scan 1970-01-02 -format %Y-%m-%d -base x -gmt 1} {expected integer but got "x"} {TCL VALUE INTEGER} -tcl 8.6
            error {clock scan 1970-01-02 -format %Y-%m-%d -base x -gmt 1} {bad seconds "x": must be now or integer} {CLOCK badOption x} -tcl 9.1
        }
        option -validate {
            value BOOLEAN
            type boolean
            default 1
            tcl 9.1
            since 1.0.0-beta.5
            summary {With a true value, the default, checks that each field of TEXT is in its range.}
            description {
                With a true value, a field out of its range is an error with the code `CLOCK invInpStr` and the name of the field: the month, the day of the month, the day of the year, the hour, the minutes, the seconds, and the day of the week. A local time that a change to daylight time skips, such as 02:30 on the day of the change, is the error `out-of-time`. The time 24:00:00 is valid and is the start of the next day.

                With a false value, a field out of its range rolls over, as in Tcl 8.6. The option is in Tcl 9.1 only.
            }
            example {clock scan 1970-02-30 -format %Y-%m-%d -gmt 1 -validate 0} 5184000
            example {clock scan 24:00:00 -format %H:%M:%S -base 0 -gmt 1} 86400
            example {clock scan 13/13/2017 -gmt 1 -validate 0} 1515801600
            example {clock scan 111 -format %d%m%y -gmt 1 -base 0} 978307200
            example {clock scan 2440588.5 -format %EJ -gmt 1 -base 0} 43200 -tcl 9.1
            example {clock scan {000101 2440588} -format {%y%m%d %J} -gmt 1 -base 0} 0
            error {clock scan 13/13/2017 -gmt 1} {unable to convert input string: invalid month} {CLOCK invInpStr month}
            error {clock scan "13:00 am" -base 0 -gmt 1} {unable to convert input string: invalid time (hour)} {CLOCK invInpStr hour}
            error {clock scan 2017-366 -format %Y-%j -gmt 1} {unable to convert input string: invalid day of year} {CLOCK invInpStr {day of year}}
            error {clock scan 1970-01-01-002 -format %Y-%m-%d-%j -gmt 1 -base 0} {unable to convert input string: ambiguous day} {CLOCK invInpStr day}
            error {clock scan "2026-03-08 02:30" -format {%Y-%m-%d %H:%M} -timezone EST5EDT,M3.2.0,M11.1.0} {unable to convert input string: invalid time (does not exist in this time-zone)} {CLOCK invInpStr out-of-time}
            error {clock scan 1970-01-02 -format %Y-%m-%d -gmt 1 -validate maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
    }

    subcommand add {
        synopsis {clock add SECONDS ?COUNT UNIT ...? ?-gmt BOOLEAN? ?-timezone ZONE? ?-locale LOCALE?}
        summary {Adds a count of days, months, or other units to a time.}
        description {
            Gives SECONDS with each COUNT of its UNIT added, in order, in the zone of `-gmt` or `-timezone`, or in the local zone. A COUNT is an integer, negative to go back. A UNIT is `seconds`, `minutes`, `hours`, `days`, `weeks`, `months`, or `years`. In Tcl 8.6 it is the word with or without the last `s`. In Tcl 9.1 it is a unique prefix of one of these words, or of `weekdays`, and `week` is `weeks`.

            Seconds, minutes, and hours add a fixed count of seconds. Days, weeks, weekdays, months, and years change the date and keep the local time. A weekday is a day from Monday to Friday: each step skips Saturday and Sunday, a count from a Saturday or a Sunday starts at the Friday before it, and 0 weekdays keeps the day. Over a change to daylight time a day is 23 or 25 hours. A month or a year that ends on a day that the new month does not have gives the last day of that month: one month after January 31 is February 29 of a leap year.

            With no COUNT and UNIT, the result is SECONDS.
        }
        returns {The count of seconds since the epoch.}
        see {{clock format} {clock scan}}
        argument SECONDS {
            type integer
            summary {The time to start from.}
        }
        argument COUNT {
            type integer
            optional
            repeats
            summary {The count of the next UNIT.}
        }
        argument UNIT {
            type word
            optional
            repeats
            values {seconds minutes hours days weeks weekdays months years}
            summary {The unit of the COUNT before it.}
        }
        example {clock add 0 1 day -gmt 1} 86400
        example {clock add 0 3 hours 2 minutes 1 second -gmt 1} 10921
        example {clock add 0 -1 day -gmt 1} -86400
        example {clock format [clock add 0 1 year 1 month 1 day -gmt 1] -format %Y-%m-%d -gmt 1} 1971-02-02
        example {clock format [clock add [clock scan 2024-01-31 -format %Y-%m-%d -gmt 1] 1 month -gmt 1] -format %Y-%m-%d -gmt 1} 2024-02-29
        example {clock add 0} 0
        example {clock format [clock add [clock scan 2013-11-23 -format %Y-%m-%d -gmt 1] 1 weekday -gmt 1] -format {%a %Y-%m-%d} -gmt 1} {Mon 2013-11-25} -note {Saturday plus one weekday.} -tcl 9.1
        example {clock add 0 1 h -gmt 1} 3600 -tcl 9.1
        error {clock add 0 1 fortnight -gmt 1} {unknown unit "fortnight", must be  years, months, weeks, days, hours, minutes or seconds} {CLOCK badUnit fortnight} -tcl 8.6
        error {clock add 0 1 fortnight -gmt 1} {bad unit "fortnight": must be years, months, week, weeks, days, weekdays, hours, minutes, or seconds} {TCL LOOKUP INDEX unit fortnight} -tcl 9.1
        error {clock add 0 1 m -gmt 1} {ambiguous unit "m": must be years, months, week, weeks, days, weekdays, hours, minutes, or seconds} {TCL LOOKUP INDEX unit m} -tcl 9.1
        error {clock add 0 x day -gmt 1} {expected integer but got "x"} {CLOCK badInt}
        error {clock add 0 1 -gmt 1} {wrong # args: should be "clock add clockval ?number units?... ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?"} {CLOCK wrongNumArgs}
        error {clock add x 1 day} {expected integer but got "x"} {TCL VALUE INTEGER} -tcl 8.6
        error {clock add x 1 day} {bad seconds "x": must be now or integer} {CLOCK badOption x} -tcl 9.1
        error {clock add 0 1 day -bogus 1} {bad option "-bogus": must be -gmt, -locale, or -timezone} {CLOCK badOption -bogus} -tcl 9.1
        error {clock add 0 1 day -bogus 1} {bad option "-bogus", must be -gmt, -locale or -timezone} {CLOCK badOption -bogus} -tcl 8.6
        option -gmt {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, adds the units in UTC.}
            description {In UTC a day is always 86,400 seconds. The option cannot go with `-timezone`.}
            example {clock add 1710003600 1 day -gmt 1} 1710090000
            error {clock add 0 1 day -gmt maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
            error {clock add 0 1 day -gmt 1 -timezone :UTC} {cannot use -gmt and -timezone in same call} {CLOCK gmtWithTimezone}
        }
        option -timezone {
            value ZONE
            type {time zone}
            summary {Adds the units in a zone, with its changes to daylight time.}
            description {ZONE has the forms of `clock format -timezone`. A day over a change to daylight time keeps the local time, so it is not 24 hours.}
            example {clock add 1710003600 1 day -timezone EST5EDT,M3.2.0,M11.1.0} 1710086400 -note {Noon of March 9, 2024 to noon of March 10: 23 hours.}
            example {clock add 1710003600 24 hours -timezone EST5EDT,M3.2.0,M11.1.0} 1710090000
            error {clock add 0 1 day -timezone bogus} {time zone "bogus" not found} {CLOCK badTimeZone bogus}
        }
        option -locale {
            value LOCALE
            type {locale name}
            default c
            summary {Names a locale, with no change to the result in ztcl.}
            description {The option is valid, for the same calls as Tcl, but the result of `add` in ztcl is the same for each locale, also for a date before the change to the Gregorian calendar.}
            example {clock add 0 1 day -locale C -gmt 1} 86400
            example {expr {[clock add -12219292801 1 day -gmt 1 -locale en] == [clock add -12219292801 1 day -gmt 1]}} 1
            noerrors {Each LOCALE is valid: a locale with no catalog has the texts of the root locale.}
        }
    }
}
