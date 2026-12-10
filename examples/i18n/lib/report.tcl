# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The report of the example: a greeting, a count of messages with the
# plural of the language, and a date, each in the locale of msgcat.
package require msgcat

namespace eval report {
    namespace import ::msgcat::mc
    # The message files of the locales: msgs/ next to lib/.
    ::msgcat::mcload [file join [file dirname [file dirname [info script]]] msgs]
}

# The plural form of a count in the language of the locale: one or
# other. msgcat has no plural rules, so the report keeps a rule for
# each language that it has.
proc report::form {n} {
    switch -- [lindex [split [::msgcat::mclocale] _] 0] {
        fr { return [expr {$n < 2 ? "one" : "other"}] }
        zh { return other }
        default { return [expr {$n == 1 ? "one" : "other"}] }
    }
}

# The text of a count of new messages. The key of each form is in the
# message files, and %d is the count.
proc report::messages {n} {
    return [mc messages.[form $n] $n]
}

# The greeting: %1$s is the name. The position keeps the order of the
# words of each language.
proc report::greeting {name} {
    return [mc "Hello, %1\$s!" $name]
}

# A date in the form of the locale. The names of the days and the
# months come from the clock messages of the message files.
proc report::date {seconds} {
    return [clock format $seconds -format [mc date.format] -locale [::msgcat::mclocale] -gmt 1]
}

# The lines of the report.
proc report::lines {name count seconds} {
    return [list [greeting $name] [messages $count] [mc "Today is %s." [date $seconds]]]
}
