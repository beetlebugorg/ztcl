# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The dev tool of ztcl (docs/dev/dev-tool.md). Run it through the entry:
#
#   ./dev help              each command, with one line
#   ./dev help COMMAND      the subcommands and the options of a command
#   ./dev COMMAND SUB ...   run a subcommand
#
# How it works:
#
# 1. The files of tools/dev/lib/ are the shared procs. Each file
#    tools/dev/NAME.tcl gives the command NAME. It declares each
#    subcommand with `dev::sub`: the name, a line of help, the table of
#    options, and the body.
# 2. This file loads each command file, finds the subcommand of the
#    command line, parses the options from the table, and runs the body.
#    Each option becomes a local variable of the body, with no dash.
# 3. A body returns normally on success. It calls `dev::fail` to stop
#    with a message and exit code 1.
#
# A table of options has three words for each option: the name, the
# default, and the help. A default of `flag` makes an option with no
# value: its variable is 1 when it is given, else 0. A name with no dash
# is a positional argument, and a name that ends in "..." takes the rest
# of the arguments as a list.

namespace eval dev {
    # The root of the tree: the folder above tools/.
    variable top [file dirname [file dirname [file normalize [info script]]]]
    # command -> its line of help.
    variable commands [dict create]
    # command -> sub -> {help options}.
    variable subs [dict create]
}

# Declares the command of the current file, with its line of help.
proc dev::command {name help} {
    variable commands
    dict set commands $name [string trim $help]
}

# Declares a subcommand: `dev::sub COMMAND SUB HELP OPTIONS BODY`. A
# subcommand with the empty name is the default of its command: it runs
# when the first argument names no subcommand.
proc dev::sub {cmd name help options body} {
    variable subs
    if {[llength $options] % 3 != 0} {
        error "dev::sub $cmd $name: each option needs a name, a default, and a help"
    }
    dict set subs $cmd $name [list [regsub -all {\s+} [string trim $help] " "] $options]
    namespace eval ::dev::cmd::$cmd {}
    proc ::dev::cmd::${cmd}::$name {o} "dict with o {}\n$body"
}

# Stops the command with a message and exit code 1.
proc dev::fail {msg} {
    return -code error -errorcode {DEV FAIL} $msg
}

# Runs gh with the arguments, as exec does. When DEV_GH is set, its
# words run in place of gh: a test sets it to a fake gh, also on Windows,
# where a script in sh does not run by its name (#2434).
proc dev::gh {args} {
    set cmd [expr {[info exists ::env(DEV_GH)] ? $::env(DEV_GH) : "gh"}]
    exec {*}$cmd {*}$args
}

# Parses the arguments of a subcommand against its table of options.
# The result is a dict: variable name -> value.
proc dev::parse {cmd name options argv} {
    set o [dict create]
    set positional {}
    foreach {opt default help} $options {
        if {[string index $opt 0] eq "-"} {
            dict set o [string range $opt 1 end] [expr {$default eq "flag" ? 0 : $default}]
        } else {
            lappend positional $opt
            dict set o [string trimright $opt .] $default
        }
    }
    set rest {}
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set arg [lindex $argv $i]
        if {$arg eq "--"} {
            lappend rest {*}[lrange $argv $i+1 end]
            break
        }
        if {[string index $arg 0] ne "-" || $arg eq "-"} {
            lappend rest $arg
            continue
        }
        set at [lsearch -exact [lmap {opt d h} $options {set opt}] $arg]
        if {$at < 0} {
            fail "$cmd $name: unknown option $arg (./dev help $cmd)"
        }
        set default [lindex $options [expr {$at * 3 + 1}]]
        if {$default eq "flag"} {
            dict set o [string range $arg 1 end] 1
        } elseif {$i + 1 >= [llength $argv]} {
            fail "$cmd $name: $arg needs a value"
        } else {
            dict set o [string range $arg 1 end] [lindex $argv [incr i]]
        }
    }
    foreach p $positional {
        set var [string trimright $p .]
        if {[string match *... $p]} {
            dict set o $var $rest
            set rest {}
        } elseif {[llength $rest] > 0} {
            dict set o $var [lindex $rest 0]
            set rest [lrange $rest 1 end]
        } elseif {[dict get $o $var] eq ""} {
            fail "$cmd $name: $p is missing"
        }
    }
    if {[llength $rest] > 0} {
        fail "$cmd $name: too many arguments: $rest"
    }
    return $o
}

# Text in lines of at most `width` characters, each one after `indent`.
proc dev::wrap {text indent {width 76}} {
    set lines {}
    set line ""
    foreach word [split $text " "] {
        if {$line ne "" && [string length "$indent$line $word"] > $width} {
            lappend lines $indent$line
            set line $word
        } else {
            set line [string trimleft "$line $word"]
        }
    }
    lappend lines $indent$line
    join $lines \n
}

# Prints the help: each command, or the subcommands of one command.
proc dev::help {{cmd ""}} {
    variable commands
    variable subs
    if {$cmd eq ""} {
        puts "usage: ./dev COMMAND SUBCOMMAND ?OPTIONS?\n"
        dict for {c line} $commands {
            puts [format "  %-9s %s" $c $line]
        }
        puts "\n./dev help COMMAND gives the subcommands and the options of a command."
        return
    }
    if {![dict exists $commands $cmd]} {
        fail "no command $cmd (./dev help)"
    }
    puts "./dev $cmd: [dict get $commands $cmd]\n"
    dict for {name spec} [dict get $subs $cmd] {
        lassign $spec line options
        set words [lmap {opt d h} $options {
            if {[string index $opt 0] eq "-"} continue
            string toupper $opt
        }]
        puts "  [join [concat ./dev $cmd $name $words]]"
        puts [wrap $line "      "]
        foreach {opt default h} $options {
            if {[string index $opt 0] ne "-"} continue
            set value [expr {$default eq "flag" ? "" : " VALUE"}]
            set shown [expr {$default in {flag ""} ? "" : " (default $default)"}]
            puts [format "      %-16s %s%s" $opt$value $h $shown]
        }
    }
}

# Loads the libraries of tools/dev/lib/, then each command file. The
# files run at the global level, so that their names resolve from ::, as
# in a script. The panel (tools/dev/panel/) loads the tool this way.
proc dev::load {} {
    variable top
    foreach f [concat \
            [lsort [glob -directory [file join $top tools dev lib] *.tcl]] \
            [lsort [glob -directory [file join $top tools dev] *.tcl]]] {
        uplevel #0 [list source $f]
    }
}

proc dev::main {argv} {
    variable subs
    load
    set cmd [lindex $argv 0]
    set name [lindex $argv 1]
    if {$cmd in {"" help -h --help}} {
        help [lindex $argv 1]
        return
    }
    if {![dict exists $subs $cmd]} {
        fail "no command $cmd (./dev help)"
    }
    set rest [lrange $argv 2 end]
    if {![dict exists $subs $cmd $name] && [dict exists $subs $cmd ""]} {
        # The default subcommand of the command takes each argument.
        set name ""
        set rest [lrange $argv 1 end]
    }
    if {$name in {help -h --help} || ($name eq "" && ![dict exists $subs $cmd ""])} {
        help $cmd
        return
    }
    if {![dict exists $subs $cmd $name]} {
        fail "$cmd has no subcommand $name (./dev help $cmd)"
    }
    set options [lindex [dict get $subs $cmd $name] 1]
    ::dev::cmd::${cmd}::$name [parse $cmd $name $options $rest]
}

# A script that sets ::dev::embedded before it sources this file gets the
# procs and no run of a command.
if {[info exists ::dev::embedded]} return
if {[catch {dev::main $argv} msg opts]} {
    if {[lrange [dict get $opts -errorcode] 0 1] eq {POSIX EPIPE}} {
        # The reader of the output stopped, as `./dev ... | head` does.
        exit 0
    } elseif {[dict get $opts -errorcode] eq {DEV FAIL}} {
        puts stderr "dev: $msg"
    } else {
        puts stderr [dict get $opts -errorinfo]
    }
    exit 1
}
