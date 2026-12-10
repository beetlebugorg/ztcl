# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# i18n-report: the start. It picks the locale and prints the report.
#
#   ztcl run [--lang LOCALE] NAME COUNT ?SECONDS?
#
# --lang gives the locale, such as de or zh_cn. With no --lang, the
# locale is the one of msgcat: under a tclsh, the locale of LC_ALL,
# LC_MESSAGES, or LANG, and c under ztcl run, which has no environment.
# SECONDS gives the date, the time of the clock by default.
package require msgcat

if {[lindex $argv 0] eq "--lang"} {
    set argv [lassign $argv - lang]
    msgcat::mclocale $lang
}
if {[llength $argv] < 2} {
    puts stderr "usage: main.tcl ?--lang LOCALE? NAME COUNT ?SECONDS?"
    exit 1
}
lassign $argv name count seconds
if {$seconds eq ""} { set seconds [clock seconds] }
source [file join [file dirname [info script]] lib report.tcl]
foreach line [report::lines $name $count $seconds] { puts $line }
