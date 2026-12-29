# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The entries of the command reference in Tcl (docs/dev/reference-format.md).
#
# ztcl and ztk have the same copy of this file. Each repository has its
# settings in docs/reference/_settings.tcl, and each other .tcl file of
# that folder is one entry: one command, or one ztk widget.
#
# An entry is a script in a small vocabulary of declarations: command,
# subcommand, option, argument, synopsis, summary, description, example,
# error, since, see, and the others of KEYS below. The loader runs each
# file in a safe child interpreter with no command of its own: each
# global command and each namespace is gone, and each word of the
# vocabulary is an alias to a proc of this file. A file that calls exec,
# open, source, set, or any other command fails with "invalid command
# name". selftest checks that.
#
# Subcommands:
#   lint                 checks the shape of each entry and the coverage
#                        rules: a one-sentence summary, a description,
#                        an example, and an error of each command,
#                        subcommand, and option.
#   check RUNNER ?NAME?  runs the examples and the errors with RUNNER in
#                        each Tcl release of the settings, and compares
#                        the result, the output, the message, and the
#                        -errorcode.
#   looks FILE           writes the pictures of the entries (`look`) as a
#                        Tcl list, one dict for each: the file name, the
#                        widget, the option or the state, the value, and
#                        the options of `-with`. A program of the widgets
#                        (tools/ref-looks.tcl of ztk) draws them.
#   widgets FILE         writes each widget entry as a Tcl list: its name
#                        and the names of its options, for a check of the
#                        options of the real widget (tools/ref-coverage.tcl
#                        of ztk).
#   pages FILE           writes the pages of the entries as JSON: the
#                        folder, the title, the meta description, the
#                        JSON-LD, and the HTML body of each page. A link
#                        of a page is href="refdoc:TARGET", for the site
#                        build to resolve.
#   legacy FILE          writes each entry as JSON in the shape of an
#                        entry of docs/reference/AREA.txt (ztcl only).
#   convert RUNNER NAME ?-remove?
#                        writes the text entry NAME of AREA.txt as
#                        docs/reference/SLUG.tcl, and checks that each
#                        fact of the old entry is in the new file.
#   selftest             checks that a file cannot run a command.
#
# Run it with the capabilities interp, file, channels, and exec:
#   zig-out/bin/ztcl --tclsh --allow interp,file,channels,exec tools/refdoc.tcl lint
#   zig-out/bin/ztk --headless --allow interp,exec tools/refdoc.tcl lint
# The check gives the examples data folders of their own with env too:
#   zig-out/bin/ztk --headless --allow interp,exec,env tools/refdoc.tcl check zig-out/bin/ztk

# nameorder: the order of each list of commands.
source [file join [file dirname [file normalize [info script]]] docs name-order.tcl]

namespace eval refdoc {
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable folder [file join $root docs reference]

    # The words of an entry file and what each one does:
    #   block    NAME BODY: a new node, with BODY run inside it
    #   prose    one text: dedented, a paragraph is split by an empty line
    #   text     one text, as it is
    #   repeat   one text, added to a list
    #   list     one list, added to a list
    #   flag     no argument
    #   special  example, error, choice
    variable KEYS {
        command block subcommand block option block argument block
        summary prose description prose returns prose noerrors prose
        since text tcl text ztcl text capability text module text cost text page text area text kind text setup text
        type text default text value text dbname text dbclass text
        synopsis repeat release repeat difference repeat
        see list names list flags list values list
        optional flag repeats flag
        example special error special choice special
        look special binding special event special state special
    }
    # The keys of each kind of node. A key in REQUIRED must be there.
    variable ALLOWED
    array set ALLOWED {
        command {area kind since setup synopsis summary description returns tcl ztcl capability module flags cost names page see release difference noerrors argument option example error subcommand look binding event state}
        subcommand {since synopsis summary description returns tcl ztcl capability flags cost see release difference noerrors argument option example error}
        option {value type default values choice summary description since tcl ztcl see noerrors dbname dbclass example error look}
        argument {type summary description default optional repeats values choice}
    }
    variable REQUIRED
    array set REQUIRED {
        command {area since synopsis summary description}
        subcommand {synopsis summary description returns}
        option {type summary description}
        argument {type summary}
    }
    # The plural name of each child list in a node.
    variable CHILD {subcommand subs option options argument args example examples error errors choice choices look looks binding bindings event events state states}

    variable N
    variable stack {}
    variable seq 0
    variable runs 0
}

# ---------------------------------------------------------------------------
# Files and text.

proc refdoc::readfile {path} {
    set fh [open $path r]
    fconfigure $fh -encoding utf-8
    set text [read $fh]
    close $fh
    return $text
}

proc refdoc::writefile {path text} {
    set fh [open $path w]
    fconfigure $fh -encoding utf-8 -translation lf
    puts -nonewline $fh $text
    close $fh
}

# The text of a block with no empty first and last lines, and with the
# indent of its least indented line removed. A text of one line stays
# as it is.
proc refdoc::dedent {text} {
    if {[string first "\n" $text] < 0} { return $text }
    set lines [split $text "\n"]
    while {[llength $lines] && [string trim [lindex $lines 0]] eq ""} { set lines [lrange $lines 1 end] }
    while {[llength $lines] && [string trim [lindex $lines end]] eq ""} { set lines [lrange $lines 0 end-1] }
    set indent -1
    foreach l $lines {
        if {[string trim $l] eq ""} continue
        set n [expr {[string length $l] - [string length [string trimleft $l " "]]}]
        if {$indent < 0 || $n < $indent} { set indent $n }
    }
    set out {}
    foreach l $lines { lappend out [string trimright [string range $l $indent end]] }
    return [join $out "\n"]
}

proc refdoc::slug {name} {
    set s [string trim [regsub -all {[^A-Za-z0-9_-]+} [string trim $name :] -] -]
    expr {$s eq "" ? "op" : $s}
}

# ---------------------------------------------------------------------------
# The loader.

proc refdoc::new {kind name} {
    variable N
    variable seq
    set id [incr seq]
    set N($id) [dict create node $kind name $name]
    return $id
}

proc refdoc::get {id key {default ""}} {
    variable N
    if {[dict exists $N($id) $key]} { return [dict get $N($id) $key] }
    return $default
}

proc refdoc::has {id key} {
    variable N
    dict exists $N($id) $key
}

proc refdoc::put {id key value} {
    variable N
    dict set N($id) $key $value
}

proc refdoc::add {id key value} {
    variable N
    dict lappend N($id) $key $value
}

# One declaration of an entry file. KEY is the word, and the stack has
# the node that the word is in.
proc refdoc::decl {key args} {
    variable KEYS
    variable ALLOWED
    variable CHILD
    variable stack
    variable doc
    set how [dict get $KEYS $key]
    if {$key eq "command"} {
        if {[llength $stack]} { error "command inside a [get [lindex $stack end] node]" }
    } else {
        if {![llength $stack]} { error "$key outside of command" }
        set id [lindex $stack end]
        set kind [get $id node]
        if {$key ni $ALLOWED($kind)} { error "$key is not a key of $kind [get $id name]" }
    }
    switch -- $how {
        block {
            if {[llength $args] != 2} { error "wrong # args: should be \"$key NAME BODY\"" }
            lassign $args name body
            set child [new $key $name]
            if {$key eq "command"} {
                variable top $child
            } else {
                add $id [dict get $CHILD $key] $child
            }
            lappend stack $child
            try {
                interp eval $doc $body
            } finally {
                set stack [lrange $stack 0 end-1]
            }
        }
        prose - text {
            if {[llength $args] != 1} { error "wrong # args: should be \"$key TEXT\"" }
            if {[has $id $key]} { error "a second $key in [get $id name]" }
            put $id $key [expr {$how eq "prose" ? [dedent [lindex $args 0]] : [lindex $args 0]}]
        }
        repeat {
            if {[llength $args] != 1} { error "wrong # args: should be \"$key TEXT\"" }
            add $id $key [lindex $args 0]
        }
        list {
            if {[llength $args] != 1} { error "wrong # args: should be \"$key LIST\"" }
            put $id $key [concat [get $id $key] [lindex $args 0]]
        }
        flag {
            if {[llength $args] != 0} { error "wrong # args: should be \"$key\"" }
            put $id $key 1
        }
        special {
            switch -- $key {
                example { set pos {code result}; set opts {-output -tcl -note -platform} }
                error { set pos {code message errorcode}; set opts {-tcl -note -platform} }
                choice { set pos {name summary}; set opts {-tcl} }
                look { set pos {values}; set opts {-with -note} }
                binding - event - state { set pos {name summary}; set opts {} }
            }
            if {[llength $args] < [llength $pos] || ([llength $args] - [llength $pos]) % 2} {
                error "wrong # args: should be \"$key [string toupper [join $pos { }]] ?OPTION VALUE ...?\""
            }
            set item {}
            foreach p $pos v [lrange $args 0 [llength $pos]-1] {
                # As text: expr would give a result such as 0xff as 255.
                if {$p eq "code"} { set v [dedent $v] }
                dict set item $p $v
            }
            foreach {o v} [lrange $args [llength $pos] end] {
                if {$o ni $opts} { error "bad option \"$o\" of $key: must be [join $opts {, }]" }
                dict set item [string range $o 1 end] $v
            }
            add $id [dict get $CHILD $key] $item
        }
    }
    return
}

# A safe interpreter with only the words of the vocabulary.
proc refdoc::sandbox {} {
    variable KEYS
    set i [interp create -safe]
    interp eval $i {foreach ns [namespace children ::] {namespace delete $ns}}
    foreach c [interp eval $i {info commands}] {
        if {$c ne "rename"} { interp eval $i [list rename $c {}] }
    }
    interp eval $i {rename rename {}}
    foreach key [dict keys $KEYS] {
        interp alias $i $key {} ::refdoc::decl $key
    }
    return $i
}

# Runs one file in the sandbox. Gives the node of its command. The files
# share one sandbox: its only commands are the keys, which keep no state
# there, and a new safe interp for each file was most of the load time.
proc refdoc::loadfile {path} {
    variable doc
    variable top
    variable stack {}
    set top ""
    if {![info exists doc]} { set doc [sandbox] }
    try {
        interp eval $doc [readfile $path]
    } on error {msg} {
        error "[file tail $path]: $msg"
    }
    if {$top eq ""} { error "[file tail $path]: no command" }
    put $top file "docs/reference/[file tail $path]"
    return $top
}

proc refdoc::settings {} {
    variable folder
    variable S
    if {[info exists S]} { return $S }
    set S [dict create prefix reference/ index_label Commands flags {} epilog {} shell {} release {}]
    set i [interp create -safe]
    interp eval $i {foreach ns [namespace children ::] {namespace delete $ns}}
    foreach c [interp eval $i {info commands}] { if {$c ne "rename"} { interp eval $i [list rename $c {}] } }
    interp eval $i {rename rename {}}
    interp alias $i setting {} ::refdoc::setting
    interp alias $i release {} ::refdoc::release
    try {
        interp eval $i [readfile [file join $folder _settings.tcl]]
    } on error {msg} {
        error "_settings.tcl: $msg"
    } finally {
        interp delete $i
    }
    if {![dict exists $S index]} { dict set S index [dict get $S prefix] }
    return $S
}

proc refdoc::setting {key value} {
    variable S
    dict set S $key $value
    return
}

proc refdoc::release {name flags} {
    variable S
    dict lappend S release [dict create name $name flags $flags]
    return
}

proc refdoc::releases {} {
    set out {}
    foreach r [dict get [settings] release] { lappend out [dict get $r name] }
    return $out
}

# The name of the subcommand SUB of the entry ID as a script writes it.
# The commands of a family such as `tsv` are no ensemble: the synopsis of
# each starts with `tsv::set`, and not with `tsv set`.
proc refdoc::shown_name {id sub} {
    set names {}
    foreach line [get $sub synopsis] { lappend names [string trimleft [lindex [split $line] 0] :] }
    set name [lindex $names 0]
    if {[llength [lsort -unique $names]] != 1 || $name eq [get $id name] || ![string match "*::[get $sub name]" $name]} { return [get $sub full] }
    return $name
}

# The name that a page shows for the full name FULL of an entry or of a
# subcommand.
proc refdoc::shown {full} {
    variable SHOWN
    if {[info exists SHOWN($full)]} { return $SHOWN($full) }
    return $full
}

# The entries in the order of their area and of their file name. Each
# subcommand gets `full`, its full name. Errors in the files stop the
# run with each message.
proc refdoc::loadall {{only {}}} {
    variable folder
    variable SHOWN
    set entries {}
    set problems {}
    foreach path [lsort [glob -nocomplain -directory $folder *.tcl]] {
        if {[file tail $path] eq "_settings.tcl"} continue
        if {[catch {loadfile $path} id]} {
            lappend problems $id
            continue
        }
        if {[llength $only] && [get $id name] ni $only} continue
        put $id full [get $id name]
        foreach s [get $id subs] {
            put $s full "[get $id name] [get $s name]"
            set SHOWN([get $s full]) [shown_name $id $s]
        }
        lappend entries $id
    }
    set names {}
    foreach e $entries {
        if {[get $e name] in $names} { lappend problems "two entries for [get $e name]" }
        lappend names [get $e name]
    }
    if {[llength $problems]} { error [join $problems "\n"] }
    set areas [dict get [settings] areas]
    set keyed {}
    foreach e [nameorder [concat {*}[lmap e $entries { list [get $e name] $e }]]] {
        set a [lsearch -exact $areas [get $e area]]
        lappend keyed [list [expr {$a < 0 ? [llength $areas] : $a}] $e]
    }
    return [lmap k [lsort -index 0 -integer $keyed] { lindex $k 1 }]
}

# The subcommands of an entry in the order of the lists of the site. The
# file keeps its own order, because its examples run in that order.
proc refdoc::subs {e} {
    return [nameorder [concat {*}[lmap s [get $e subs] { list [get $s name] $s }]]]
}

# ---------------------------------------------------------------------------
# lint: the shape and the coverage rules.

proc refdoc::one_sentence {text} {
    set plain [regsub -all {`[^`]*`} $text x]
    expr {[string index $plain end] eq "." && ![regexp {[.!?] +[A-Z0-9`]} [string range $plain 0 end-1]]}
}

proc refdoc::lint_node {id where {insub 0}} {
    variable REQUIRED
    set kind [get $id node]
    set problems {}
    # An option of a subcommand needs only a type and a summary.
    set short [expr {$kind eq "option" && $insub}]
    set req $REQUIRED($kind)
    if {$short} { set req {type summary} }
    foreach k $req {
        if {![has $id $k]} { lappend problems "$where: no `$k`" }
    }
    if {[has $id summary] && ![one_sentence [get $id summary]]} {
        lappend problems "$where: the summary is not one sentence: [get $id summary]"
    }
    if {$kind in {command subcommand option}} {
        if {$kind eq "command" && ![llength [get $id subs]] && ![has $id returns]} {
            lappend problems "$where: no `returns`"
        }
        if {!$short && ![llength [get $id examples]]} { lappend problems "$where: no example" }
        if {!$short && ![llength [get $id errors]] && ![has $id noerrors]} { lappend problems "$where: no error, and no `noerrors`" }
        foreach key {examples errors} {
            foreach x [get $id $key] {
                if {[dict exists $x tcl] && [dict get $x tcl] ni [releases]} {
                    lappend problems "$where: a $key item of the release [dict get $x tcl]: no such release in _settings.tcl"
                }
            }
        }
    }
    if {[has $id tcl] && [get $id tcl] ni [releases]} {
        lappend problems "$where: the release [get $id tcl] is not in _settings.tcl"
    }
    # `ztcl VERSION`: not in Tcl, so it has no `tcl` release.
    if {[has $id ztcl]} {
        if {![regexp {^\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?$} [get $id ztcl]]} {
            lappend problems "$where: `ztcl [get $id ztcl]` is not a version such as 1.0.0-beta.17"
        }
        if {[has $id tcl]} { lappend problems "$where: `ztcl` and `tcl` in one item" }
    }
    # Each option that the synopsis of a subcommand names has an `option`.
    # The word `-option` is a placeholder for any option.
    if {$kind eq "subcommand" && [has $id synopsis]} {
        set names {}
        foreach o [get $id options] { lappend names [get $o name] }
        foreach {- n} [regexp -all -inline {\?(-[A-Za-z0-9-]+)} [get $id synopsis]] {
            if {$n ne "-option" && $n ne "--" && ![regexp {^-[A-Z0-9-]+$} $n] && $n ni $names} { lappend problems "$where: the synopsis has $n, and the subcommand has no `option $n`" }
        }
    }
    # A link of the text names a page of the site, such as
    # modules/wasm/#components. The site build stops at a link to a
    # Markdown file or at one that climbs with ../, and the gate of a land
    # builds no site. Code in backquotes and the examples are no links.
    foreach k {summary description returns} {
        if {![has $id $k]} continue
        foreach {- target} [regexp -all -inline {\]\(([^)\s]+)\)} [regsub -all {`[^`]*`} [get $id $k] x]] {
            if {[regexp {^[a-z]+:} $target]} continue
            if {[regexp {\.md(#|$)|(^|/)\.\./} $target]} {
                lappend problems "$where: the link $target names a file: name the page of the site, such as modules/wasm/#components"
            }
        }
    }
    variable N
    if {[string match *TODO* $N($id)]} { lappend problems "$where: TODO" }
    foreach s [get $id subs] { lappend problems {*}[lint_node $s "$where subcommand [get $s name]"] }
    foreach o [get $id options] { lappend problems {*}[lint_node $o "$where option [get $o name]" [expr {$kind eq "subcommand"}]] }
    foreach a [get $id args] { lappend problems {*}[lint_node $a "$where argument [get $a name]"] }
    return $problems
}

proc refdoc::lint {} {
    set entries [loadall]
    set problems {}
    foreach e $entries {
        if {[get $e area] ni [dict get [settings] areas]} {
            lappend problems "[get $e file]: the area [get $e area] is not in _settings.tcl"
        }
        lappend problems {*}[lint_node $e [get $e file]]
    }
    # Each name of `see` needs a page: the site build fails on a link to a
    # command with no page.
    set pages {}
    foreach e $entries {
        dict set pages [get $e full] 1
        foreach t [get $e subs] { dict set pages [get $t full] 1 }
    }
    # A command page of docs/commands/ in the list of the site counts too:
    # its line is FILE PATH TITLE.
    foreach line [split [exec cat docs/site/fm/pages.fm] \n] {
        if {[regexp {^docs/commands/\S+ \S+ (\S+)$} [string trim $line] -> name]} { dict set pages $name 1 }
    }
    foreach e $entries {
        foreach t [list $e {*}[get $e subs]] {
            foreach o [list $t {*}[get $t options]] {
                foreach s [get $o see] {
                    if {![dict exists $pages $s]} {
                        lappend problems "[get $e file]: [get $t full]: see \"$s\": a link to a command with no page"
                    }
                }
            }
        }
    }
    if {[llength $problems]} {
        puts [join $problems "\n"]
        return 1
    }
    set subs 0
    foreach e $entries { incr subs [llength [get $e subs]] }
    puts "[llength $entries] entries, $subs subcommands, all in shape"
    return 0
}

# ---------------------------------------------------------------------------
# check: the examples and the errors, in a `ztcl` program.

proc refdoc::tclword {text} {
    return "\"[string map {\\ \\\\ \" \\\" $ \\$ [ \\[ ] \\] \n \\n} $text]\""
}

# The groups of examples that run in one process: the command, then each
# subcommand with the examples of its options. Each item is
# {where kind dict}.
# An example of an option of one release runs only in that release.
proc refdoc::inherit {x o} {
    if {[has $o tcl] && ![dict exists $x tcl]} { dict set x tcl [get $o tcl] }
    return $x
}

proc refdoc::groups {e} {
    set out {}
    foreach t [list $e {*}[get $e subs]] {
        set items {}
        set where [get $t full]
        set n 0
        foreach x [get $t examples] { lappend items [list "$where example [incr n]" example $x] }
        foreach o [get $t options] {
            set n 0
            foreach x [get $o examples] { lappend items [list "$where [get $o name] example [incr n]" example [inherit $x $o]] }
        }
        set n 0
        foreach x [get $t errors] { lappend items [list "$where error [incr n]" error $x] }
        foreach o [get $t options] {
            set n 0
            foreach x [get $o errors] { lappend items [list "$where [get $o name] error [incr n]" error [inherit $x $o]] }
        }
        set tcl [get $t tcl [get $e tcl]]
        set flags [concat [get $e flags] [expr {$t eq $e ? {} : [get $t flags]}]]
        lappend out [list $where $tcl $flags $items]
    }
    return $out
}

proc refdoc::run {runner flags release items {setup {}}} {
    # The setup of the entry, such as `package require`, runs first.
    set script "$setup\n"
    foreach item $items {
        append script "puts -nonewline \"\\x1d\"\n"
        append script "set ::__s [tclword [dict get [lindex $item 2] code]]\n"
        append script "set ::__c \[catch {uplevel #0 \$::__s} ::__v ::__o\]\n"
        append script "puts -nonewline \"\\x1f\$::__c\\x1f\$::__v\\x1f\[expr {\[dict exists \$::__o -errorcode\] ? \[dict get \$::__o -errorcode\] : {}}\]\\x1e\"\n"
    }
    append script [dict get [settings] epilog] "\n"
    # Each run has a new empty folder of zig-out/ as its working folder, so
    # an example that makes files, also with `--root .`, makes them there.
    variable root
    variable runs
    # On Windows a program that an example started, such as a shell of
    # ztcl::pty, can hold its folder for a moment after the `ztcl` program ends,
    # so a folder that cannot be deleted stays, and the run uses the next one.
    # The name has the process id, for the parts of tools/doc-examples.tcl
    # --shard that run at the same time.
    set dir [file join $root zig-out refdoc-run [pid]-[incr runs]]
    while {[catch {file delete -force $dir}]} {
        set dir [file join $root zig-out refdoc-run [pid]-[incr runs]]
    }
    file mkdir $dir
    set path [file join $dir examples.tcl]
    writefile $path $script
    set args [concat [dict get [settings] flags] [dict get $release flags] $flags]
    # The examples show the paths of a root with the POSIX rules, such as
    # /docs, so a root on Windows uses those rules too.
    if {$::tcl_platform(platform) eq "windows" && "--root" in $args && "--root-paths" ni $args} {
        lappend args --root-paths posix
    }
    lappend args $path
    set here [pwd]
    cd $dir
    # The data folders of the user are in the folder of the run, so an
    # example that writes to the data folder of the user writes there.
    # Without the capability env, the `ztcl` program gives exec no environment,
    # and the child has no HOME.
    set saved {}
    if {[array exists ::env]} {
        foreach k {HOME XDG_DATA_HOME} {
            if {[info exists ::env($k)]} { dict set saved $k $::env($k) }
        }
        set ::env(HOME) $dir
        set ::env(XDG_DATA_HOME) [file join $dir data]
    }
    try {
        catch {exec -ignorestderr -- $runner {*}$args} out
        # The runner writes UTF-8, and exec reads in the system encoding,
        # which follows the locale: iso8859-1 with no LANG.
        if {[encoding system] ne "utf-8"} {
            set out [encoding convertfrom utf-8 [encoding convertto [encoding system] $out]]
        }
    } finally {
        if {[array exists ::env]} {
            foreach k {HOME XDG_DATA_HOME} {
                if {[dict exists $saved $k]} { set ::env($k) [dict get $saved $k] } else { unset -nocomplain ::env($k) }
            }
        }
        cd $here
        catch {file delete -force $dir}
    }
    set got {}
    foreach chunk [lrange [split $out "\x1d"] 1 end] {
        if {[regexp {^(.*)\x1f(\d+)\x1f(.*)\x1f(.*)\x1e} $chunk -> o c v ec]} {
            lappend got [list $o $c $v $ec]
        } else {
            lappend got {}
        }
    }
    return [list $out $got]
}

# True when RUNNER with FLAGS has the command NAME.
proc refdoc::hasCommand {runner flags name {setup {}}} {
    variable root
    set path [file join $root zig-out refdoc-probe-[pid].tcl]
    writefile $path "catch [list $setup]\nputs \[llength \[info commands [list $name]\]\]"
    set ok [expr {![catch {exec $runner {*}[dict get [settings] flags] {*}$flags $path} out] && [string trim $out] eq "1"}]
    file delete $path
    return $ok
}

proc refdoc::check {runner {only {}}} {
    set entries [loadall $only]
    set rels [dict get [settings] release]
    if {![llength $rels]} { set rels [list [dict create name {} flags {}]] }
    set count 0
    set fails {}
    foreach e $entries {
        # A command of an optional module, such as `module sqlite`, runs
        # only in a runner with that module.
        if {[has $e module] && ![hasCommand $runner [get $e flags] [get $e name] [expr {[has $e setup] ? [get $e setup] : ""}]]} {
            puts "skip [get $e file]: no module [get $e module] in $runner"
            continue
        }
        foreach group [groups $e] {
            lassign $group label tcl flags items
            foreach r $rels {
                set rel [dict get $r name]
                if {$tcl ne "" && $rel ne "" && $tcl ne $rel} continue
                set run {}
                foreach item $items {
                    set x [lindex $item 2]
                    # -platform unix marks an item of a command that only
                    # a POSIX host has, such as the mode bits of a file.
                    if {[dict exists $x platform] && [dict get $x platform] ne $::tcl_platform(platform)} continue
                    if {$rel eq "" || ![dict exists $x tcl] || [dict get $x tcl] eq $rel} { lappend run $item }
                }
                if {![llength $run]} continue
                lassign [run $runner $flags $r $run [get $e setup]] out got
                set tag [expr {$rel eq "" ? "" : " (Tcl $rel)"}]
                if {[llength $got] != [llength $run]} {
                    lappend fails "[get $e file]: $label$tag: [llength $got] of [llength $run] examples ran: [string trim $out]"
                    continue
                }
                foreach item $run g $got {
                    lassign $item where kind x
                    incr count
                    if {![llength $g]} {
                        lappend fails "[get $e file]: $where$tag: no record"
                        continue
                    }
                    lassign $g output code value ecode
                    set c [dict get $x code]
                    if {$kind eq "example"} {
                        set want [dict get $x result]
                        # Not with expr: it makes the number 40 of "40\n".
                        set wout ""
                        if {[dict exists $x output]} {set wout [dict get $x output]}
                        if {$code ne "0"} {
                            lappend fails "[get $e file]: $where$tag: [list $c] gave the error [list $value]"
                        } elseif {$value ne $want} {
                            lappend fails "[get $e file]: $where$tag: [list $c] gave [list $value], want [list $want]"
                        } elseif {$output ne $wout} {
                            lappend fails "[get $e file]: $where$tag: [list $c] printed [list $output], want [list $wout]"
                        }
                    } else {
                        if {$code ne "1"} {
                            lappend fails "[get $e file]: $where$tag: [list $c] gave no error: [list $value]"
                        } elseif {$value ne [dict get $x message]} {
                            lappend fails "[get $e file]: $where$tag: [list $c] gave the message [list $value], want [list [dict get $x message]]"
                        } elseif {$ecode ne [dict get $x errorcode]} {
                            lappend fails "[get $e file]: $where$tag: [list $c] gave -errorcode [list $ecode], want [list [dict get $x errorcode]]"
                        }
                    }
                }
            }
        }
    }
    foreach f $fails { puts "FAIL $f" }
    puts "$count examples and errors, [expr {[llength $fails] ? [llength $fails] : "no"}] failures"
    return [expr {[llength $fails] ? 1 : 0}]
}

# ---------------------------------------------------------------------------
# JSON.

proc refdoc::jstr {s} {
    variable JMAP
    if {![info exists JMAP]} {
        set JMAP [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t]
        for {set c 0} {$c < 32} {incr c} {
            if {$c in {9 10 13}} continue
            lappend JMAP [format %c $c] [format \\u%04x $c]
        }
    }
    return "\"[string map $JMAP $s]\""
}

proc refdoc::jobj {args} {
    set out {}
    foreach {k v} $args { lappend out "[jstr $k]: $v" }
    return "{[join $out {, }]}"
}

proc refdoc::jlist {items} {
    return "\[[join $items {, }]\]"
}

proc refdoc::jstrs {items} {
    set out {}
    foreach i $items { lappend out [jstr $i] }
    return [jlist $out]
}

# ---------------------------------------------------------------------------
# The pages.

proc refdoc::esc {s} {
    string map {& &amp; < &lt; > &gt; \" &quot; ' &#x27;} $s
}

# A link target of the text as an href that the site build resolves.
proc refdoc::href {target} {
    return "refdoc:[esc $target]"
}

# The HTML of one paragraph: `code`, *emphasis*, and [text](target).
proc refdoc::inline {text} {
    set out {}
    set pos 0
    set re {`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*([^*\s][^*]*)\*}
    while {[regexp -indices -start $pos $re $text all code ltext ltarget em]} {
        lassign $all s e
        append out [esc [string range $text $pos $s-1]]
        if {[lindex $code 0] >= 0} {
            append out "<code>[esc [string range $text {*}$code]]</code>"
        } elseif {[lindex $ltext 0] >= 0} {
            append out "<a href=\"[href [string range $text {*}$ltarget]]\">[inline [string range $text {*}$ltext]]</a>"
        } else {
            append out "<em>[esc [string range $text {*}$em]]</em>"
        }
        set pos [expr {$e + 1}]
    }
    append out [esc [string range $text $pos end]]
    return $out
}

# The HTML of a text: paragraphs split by an empty line, and lists with
# a line `- ` for each item.
proc refdoc::blocks {text} {
    set out {}
    set paras [split [string map [list "\n\n" "\x00"] [regsub -all {\n[ \t]*\n} [string trim $text] "\n\n"]] "\x00"]
    foreach para $paras {
        set lines [split [string trim $para] "\n"]
        if {[llength $lines] == 1 && [regexp {^(#{3,4}) (.+)$} [lindex $lines 0] -> marks title]} {
            # A heading of a part of the description, with the anchor of
            # the GitHub form: lower case, a space as -, no punctuation.
            set id [string map {" " -} [regsub -all {[^a-z0-9 _-]} [string tolower [plain $title]] ""]]
            set h [expr {[string length $marks] == 3 ? "h3" : "h4"}]
            lappend out "<$h id=\"$id\">[inline $title]</$h>"
        } elseif {[string match "|*|" [string trim [lindex $lines 0]]] && [llength $lines] >= 2
                && [regexp {^\|[-:| ]+\|$} [string trim [lindex $lines 1]]]} {
            # A table of GitHub Markdown: a head row, a rule, and rows.
            set cells {}
            foreach l $lines {
                lappend cells [lmap c [split [string range [string trim $l] 1 end-1] |] { string trim $c }]
            }
            set head {}
            foreach c [lindex $cells 0] { append head "<th>[inline $c]</th>" }
            set rows {}
            foreach r [lrange $cells 2 end] {
                append rows "<tr>[join [lmap c $r { string cat <td> [inline $c] </td> }] {}]</tr>"
            }
            lappend out "<div class=\"table\"><table><thead><tr>$head</tr></thead><tbody>$rows</tbody></table></div>"
        } elseif {[string match "- *" [lindex $lines 0]]} {
            set items {}
            set cur {}
            foreach l $lines {
                if {[string match "- *" $l] && [llength $cur]} {
                    lappend items [join $cur " "]
                    set cur {}
                }
                lappend cur [expr {[string match "- *" $l] ? [string range $l 2 end] : [string trim $l]}]
            }
            lappend items [join $cur " "]
            set lis {}
            foreach i $items { append lis "<li>[inline $i]</li>" }
            lappend out "<ul>$lis</ul>"
        } else {
            set words {}
            foreach l $lines { lappend words [string trim $l] }
            lappend out "<p>[inline [join $words " "]]</p>"
        }
    }
    return [join $out "\n"]
}

proc refdoc::plain {text} {
    set text [regsub -all {\[([^\]]+)\]\([^)]+\)} $text {\1}]
    set text [string map {` "" * ""} $text]
    return [join [regexp -all -inline {\S+} $text] " "]
}

# A synopsis line: the words in capitals are placeholders.
proc refdoc::synopsis_html {line} {
    set out {}
    set pos 0
    while {[regexp -indices -start $pos {[A-Z][A-Z0-9_]*} $line m]} {
        lassign $m s e
        append out [esc [string range $line $pos $s-1]] "<var>[esc [string range $line $s $e]]</var>"
        set pos [expr {$e + 1}]
    }
    append out [esc [string range $line $pos end]]
    return $out
}

proc refdoc::tag {tcl} {
    expr {$tcl eq "" ? "" : "<span class=\"ref-tag\">Tcl [esc $tcl] only</span>"}
}

# The tags of an item: its Tcl release, or "ztcl only, since VERSION" for
# an item that Tcl does not have.
proc refdoc::etag {id} {
    if {[has $id ztcl]} {
        return "<span class=\"ref-tag ref-zt\">ztcl only, since [esc [get $id ztcl]]</span>"
    }
    return [tag [get $id tcl]]
}

# One example as lines of a session of the shell: a comment with its
# release and its note, the command after a prompt, the output, and the
# result or the error with its -errorcode. On a site with a shell, the
# command of an example of the release of the shell is a Run link
# (class zrun of docs/site/shell.js): a click runs it in the shell.
proc refdoc::session {x kind} {
    set out {}
    if {[dict exists $x tcl]} { append out "<span class=\"ref-c\"># Tcl [esc [dict get $x tcl]] only</span>\n" }
    if {[dict exists $x note]} { append out "<span class=\"ref-c\"># [esc [dict get $x note]]</span>\n" }
    set code [string trimright [dict get $x code] "\n"]
    set lines {}
    set i 0
    foreach l [split $code "\n"] {
        lappend lines "<span class=\"ref-p\">[expr {[incr i] == 1 ? "%" : ">"}] </span>[esc $l]"
    }
    set html [join $lines "\n"]
    set shell [dict get [settings] shell]
    if {$shell ne "" && (![dict exists $x tcl] || [dict get $x tcl] eq $shell)} {
        set html "<span class=\"zrun ref-run\" role=\"button\" tabindex=\"0\" data-cmd=\"[esc $code]\" aria-label=\"Run in the shell: [esc $code]\">$html</span>"
    }
    append out $html "\n"
    if {[dict exists $x output]} { append out [esc [dict get $x output]] }
    if {$kind eq "example"} {
        set r [dict get $x result]
        append out [esc $r] [expr {$r eq "" ? "" : "\n"}]
    } else {
        append out "<span class=\"ref-err\">[esc [dict get $x message]]</span>\n"
        append out "<span class=\"ref-ec\">-errorcode [esc [dict get $x errorcode]]</span>\n"
    }
    return $out
}

# The setup of the examples of a page. A short setup of one line stays
# in the sentence. A longer setup is a block of code in a closed
# <details>, so that it does not run through the text as one long line.
proc refdoc::setup_html {e} {
    if {![has $e setup]} { return "" }
    # Remove the indent that all the lines share.
    set lines [split [string trim [get $e setup] "\n"] "\n"]
    set cut ""
    foreach l $lines {
        if {[string trim $l] eq ""} { continue }
        set n [expr {[string length $l] - [string length [string trimleft $l " "]]}]
        if {$cut eq "" || $n < $cut} { set cut $n }
    }
    if {$cut eq ""} { set cut 0 }
    set code [join [lmap l $lines { string range $l $cut end }] "\n"]
    if {[string first "\n" $code] < 0 && [string length $code] <= 60} {
        return "<p class=\"ref-setup\">Each example of this page runs after <code>[esc $code]</code>.</p>"
    }
    return "<details class=\"ref-setup\"><summary>Each example of this page runs after a setup script</summary><pre class=\"ref-ex\"><code>[esc $code]</code></pre></details>"
}

proc refdoc::examples_html {items kind} {
    if {![llength $items]} { return "" }
    set parts {}
    foreach x $items { lappend parts [session $x $kind] }
    set cls [expr {$kind eq "error" ? "ref-ex ref-ex-err" : "ref-ex"}]
    return "<pre class=\"$cls\"><code>[string trimright [join $parts "\n"] "\n"]</code></pre>"
}

# The examples and the errors of one option as one box of the shell.
proc refdoc::session_box {examples errors} {
    if {![llength $examples] && ![llength $errors]} { return "" }
    set parts {}
    foreach x $examples { lappend parts [session $x example] }
    foreach x $errors { lappend parts [session $x error] }
    return "<pre class=\"ref-ex\"><code>[string trimright [join $parts "\n"] "\n"]</code></pre>"
}

proc refdoc::values_html {id} {
    set out {}
    if {[llength [get $id values]]} {
        set vs {}
        foreach v [get $id values] { lappend vs "<code>[esc $v]</code>" }
        append out "<p>Values: [join $vs {, }].</p>"
    }
    if {[llength [get $id choices]]} {
        set rows {}
        foreach c [get $id choices] {
            set t [expr {[dict exists $c tcl] ? " [tag [dict get $c tcl]]" : ""}]
            append rows "<tr><td><code>[esc [dict get $c name]]</code></td><td>[inline [dict get $c summary]]$t</td></tr>"
        }
        append out "<div class=\"table\"><table><thead><tr><th>Value</th><th>Description</th></tr></thead><tbody>$rows</tbody></table></div>"
    }
    return $out
}

proc refdoc::default_html {id missing} {
    if {![has $id default]} { return $missing }
    set d [get $id default]
    expr {$d eq "" ? "empty" : "<code>[esc $d]</code>"}
}

proc refdoc::arguments_html {t} {
    set args [get $t args]
    if {![llength $args]} { return "" }
    set rows {}
    foreach a $args {
        set text [inline [get $a summary]]
        if {[has $a description]} { append text " " [inline [get $a description]] }
        set note ""
        if {[has $a optional] || [has $a default]} {
            set note [expr {[has $a default] ? "Optional, default [default_html $a {}]." : "Optional."}]
            set note " <span class=\"ref-note\">$note</span>"
        }
        set type [esc [get $a type]]
        append rows "<dt id=\"arg-[string tolower [slug [get $a name]]]\"><var>[esc [get $a name]]</var>[expr {$type eq "" ? "" : " <span class=\"ref-type\">$type</span>"}]</dt><dd>$text$note[values_html $a]</dd>"
    }
    return "<h2 id=\"arguments\">Arguments</h2><dl class=\"ref-args\">$rows</dl>"
}

# The table of the options, and a section for each option with its
# anchor (#-nocase), its description, its examples, and its errors.
proc refdoc::options_html {t widget} {
    set widget_name [expr {$widget ? [get $t name] : ""}]
    set opts [get $t options]
    if {![llength $opts]} { return "" }
    set db $widget
    foreach o $opts { if {[has $o dbname]} { set db 1 } }
    set head "<th>Option</th>[expr {$db ? "<th>Database name</th>" : ""}]<th>Summary</th>"
    set rows {}
    set parts {}
    foreach o $opts {
        set name [get $o name]
        set t [etag $o]
        set t [expr {$t eq "" ? "" : " $t"}]
        set dbcell [expr {$db ? "<td>[esc [get $o dbname]]</td>" : ""}]
        set type [get $o type]
        set typecell [expr {$type eq "" || $type eq "flag" ? "" : "<span class=\"ref-type\">[esc $type]</span>"}]
        set dnote [expr {[has $o default] ? " <span class=\"ref-note\">Default [default_html $o {}].</span>" : ""}]
        append rows "<tr><td><a href=\"#[esc $name]\"><code>[esc $name]</code></a>$typecell</td>$dbcell<td>[inline [get $o summary]]$dnote$t</td></tr>"
        set value [expr {[has $o value] ? " [esc [get $o value]]" : ""}]
        set body "<h3 id=\"[esc $name]\"><code>[esc $name]$value</code>$t</h3>"
        if {[has $o description]} {
            append body [blocks [get $o description]]
        } else {
            append body "<p>[inline [get $o summary]]</p>"
        }
        append body [values_html $o]
        append body [looks_html $widget_name $o]
        append body [session_box [get $o examples] [get $o errors]]
        if {![llength [get $o errors]] && [has $o noerrors]} { append body [blocks [get $o noerrors]] }
        if {[llength [get $o see]]} {
            set links {}
            foreach s [get $o see] { lappend links "<a href=\"[href cmd:$s]\"><code>[esc [shown $s]]</code></a>" }
            append body "<p>See also: [join $links {, }].</p>"
        }
        append parts "<section class=\"ref-opt\">$body</section>"
    }
    return "<h2 id=\"options\">Options</h2><div class=\"table\"><table class=\"ref-opts\"><thead><tr>$head</tr></thead><tbody>$rows</tbody></table></div>$parts"
}

# The ztk release of the site, ZTK_VERSION of docs/release.txt: the
# release program of that version draws the pictures of the reference.
# A repository with no such file (ztcl) has no release of the site.
proc refdoc::site_release {} {
    variable root
    variable site_release
    if {![info exists site_release]} {
        set site_release ""
        set f [file join $root docs release.txt]
        if {[file exists $f]} { regexp -line {^ZTK_VERSION=(\S+)$} [readfile $f] -> site_release }
    }
    return $site_release
}

# Compares two versions of ztk such as 1.0.0 and 1.0.0-beta.29, as
# `package vcompare` does: a release after each of its betas.
proc refdoc::vcompare {a b} {
    foreach v {a b} {
        if {![regexp {^([0-9.]+)(?:-([a-z]+)\.([0-9]+))?$} [set $v] -> base kind n]} { error "no version of ztk: [set $v]" }
        set $v [expr {$kind eq "" ? $base : "$base[string index $kind 0]$n"}]
    }
    package vcompare $a $b
}

# True for a widget whose `since` comes after the release of the site:
# that release program does not have the command, so the widget has no
# pictures until the release with it.
proc refdoc::unreleased {widget} {
    variable since_of
    if {![info exists since_of]} {
        set since_of {}
        foreach e [loadall] { dict set since_of [get $e name] [get $e since] }
    }
    if {![dict exists $since_of $widget]} { return 0 }
    set since [dict get $since_of $widget]
    set rel [site_release]
    expr {$since ne "" && $rel ne "" && [vcompare $since $rel] > 0}
}

# The pictures of a widget (`look`): a row for each look of an option or
# of the states of the widget. A picture is the file NAME-light.png with
# NAME-dark.png for the dark color scheme, in the folder of the looks of
# the site; the site build gives each its size. ID is the node of the
# option, or of the widget for its states (the files states-K-I, since
# an option -state has the files state-K-I).
proc refdoc::look_files {widget id} {
    set out {}
    if {[unreleased $widget]} { return $out }
    set base [slug $widget]
    set what [expr {[get $id node] eq "option" ? [slug [get $id name]] : "states"}]
    set k 0
    foreach l [get $id looks] {
        set i 0
        foreach v [dict get $l values] {
            lappend out [list $l $v "$base/$what-$k-$i"]
            incr i
        }
        incr k
    }
    return $out
}

proc refdoc::looks_html {widget id} {
    if {$widget eq "" || ![llength [get $id looks]]} { return "" }
    set option [expr {[get $id node] eq "option" ? [get $id name] : ""}]
    set out {}
    set row {}
    set last {}
    foreach f [look_files $widget $id] {
        lassign $f l v file
        if {$last ne "" && $l ne $last} {
            append out [look_row $row $last]
            set row {}
        }
        set last $l
        set with [expr {[dict exists $l with] ? [dict get $l with] : ""}]
        set label [expr {$option ne "" ? "$option [list $v]" : ($v eq "" ? "no state flag" : "state $v")}]
        set alt "$widget with [expr {$with ne "" ? "[join $with { }] and " : ""}]$label"
        lappend row "<span class=\"ref-look-cell\"><picture><source srcset=\"refdoc-look:[esc $file]-dark.png\" media=\"(prefers-color-scheme: dark)\"><img src=\"refdoc-look:[esc $file]-light.png\" alt=\"[esc $alt]\"></picture><code>[esc $label]</code></span>"
    }
    if {[llength $row]} { append out [look_row $row $last] }
    return $out
}

proc refdoc::look_row {cells l} {
    set with [expr {[dict exists $l with] ? [dict get $l with] : ""}]
    set cap [expr {$with ne "" ? "<figcaption>Each with <code>[esc [join $with { }]]</code>.[expr {[dict exists $l note] ? " [inline [dict get $l note]]" : ""}]</figcaption>" : ([dict exists $l note] ? "<figcaption>[inline [dict get $l note]]</figcaption>" : "")}]
    return "<figure class=\"ref-look\"><div class=\"ref-look-row\">[join $cells {}]</div>$cap</figure>"
}

# The bindings, the virtual events, and the states of a widget, each a
# table, with the pictures of the states.
proc refdoc::widget_html {e} {
    set out {}
    foreach {key title anchor col} {bindings Bindings bindings Event events "Virtual events" virtual-events Event states States states State} {
        set items [get $e $key]
        if {![llength $items] && !($key eq "states" && [llength [get $e looks]])} continue
        set rows {}
        foreach x $items { append rows "<tr><td><code>[esc [dict get $x name]]</code></td><td>[inline [dict get $x summary]]</td></tr>" }
        append out "<h2 id=\"$anchor\">$title</h2>"
        if {$rows ne ""} { append out "<div class=\"table\"><table><thead><tr><th>$col</th><th>Description</th></tr></thead><tbody>$rows</tbody></table></div>" }
        if {$key eq "states"} { append out [looks_html [get $e name] $e] }
    }
    return $out
}

# looks: the pictures of each widget, for the program that draws them.
proc refdoc::looks {} {
    set out {}
    foreach e [loadall] {
        if {[get $e kind command] ne "widget"} continue
        foreach id [list $e {*}[get $e options]] {
            set option [expr {$id eq $e ? "" : [get $id name]}]
            foreach f [look_files [get $e name] $id] {
                lassign $f l v file
                lappend out [dict create file $file widget [get $e name] option $option value $v \
                    with [expr {[dict exists $l with] ? [dict get $l with] : ""}]]
            }
        }
    }
    return [join $out "\n"]
}

# widgets: the name and the options of each widget entry.
proc refdoc::widgets {} {
    set out {}
    foreach e [loadall] {
        if {[get $e kind command] ne "widget"} continue
        set names {}
        foreach o [get $e options] { lappend names [get $o name] }
        lappend out [list [get $e name] $names]
    }
    return [join $out "
"]
}

proc refdoc::facts_html {t e} {
    set cfg [settings]
    set rows {}
    set cap [get $t capability [get $e capability]]
    lappend rows Capability [expr {$cap ne "" ? "<code>[esc $cap]</code>. A new interpreter does not have it until the host turns it on." : "None."}]
    set tcl [get $t tcl [get $e tcl]]
    set zt [get $t ztcl [get $e ztcl]]
    if {$zt ne ""} {
        lappend rows "Tcl release" "None. ztcl only, since [esc $zt]. Tcl does not have it."
    } elseif {[llength [releases]]} {
        lappend rows "Tcl release" [expr {$tcl ne "" ? "Tcl [esc $tcl] only." : "Tcl [join [releases] { and }]."}]
    }
    lappend rows Since "[esc [dict get $cfg product]] [esc [get $t since [get $e since]]]"
    set cost [get $t cost [get $e cost]]
    if {$cost ne ""} { lappend rows "Compute cost" [inline $cost] }
    set out {}
    foreach {k v} $rows { append out "<dt>$k</dt><dd>$v</dd>" }
    return "<dl class=\"ref-facts\">$out</dl>"
}

proc refdoc::list_section {title anchor items} {
    if {![llength $items]} { return "" }
    set lis {}
    foreach i $items { append lis "<li>[inline $i]</li>" }
    return "<h2 id=\"$anchor\">$title</h2><ul>$lis</ul>"
}

proc refdoc::jsonld {url title desc crumbs} {
    set cfg [settings]
    set items {}
    set n 0
    foreach {name u} $crumbs {
        lappend items [jobj @type [jstr ListItem] position [incr n] name [jstr $name] item [jstr $u]]
    }
    set article [jobj @type [jstr TechArticle] headline [jstr $title] description [jstr $desc] url [jstr $url] inLanguage [jstr en] \
        isPartOf [jobj @type [jstr WebSite] name [jstr [dict get $cfg product]] url [jstr [dict get $cfg site]]] \
        about [jobj @type [jstr SoftwareSourceCode] name [jstr [dict get $cfg product]] codeRepository [jstr [dict get $cfg repo]] programmingLanguage [jstr Tcl]]]
    set data [jobj @context [jstr https://schema.org] @graph [jlist [list $article [jobj @type [jstr BreadcrumbList] itemListElement [jlist $items]]]]]
    return "<script type=\"application/ld+json\">[string map {</ <\\/} $data]</script>"
}

# The pages of the entries as a JSON list: page (the folder from the
# root of the site), title, description, head, and body.
proc refdoc::pages {} {
    set cfg [settings]
    set prefix [dict get $cfg prefix]
    set index [dict get $cfg index]
    set label [dict get $cfg index_label]
    set site [dict get $cfg site]
    set out {}
    foreach e [loadall] {
        set top "$prefix[slug [get $e name]]/"
        set kind [get $e kind command]
        foreach t [list $e {*}[subs $e]] {
            set sub [expr {$t ne $e}]
            set page [expr {$sub ? "$top[slug [get $t name]]/" : $top}]
            set title [shown [get $t full]]
            set desc [plain [get $t summary]]
            set crumbs [list $label $site$index [get $e name] $site$top]
            if {$sub} { lappend crumbs $title $site$page }
            set nav "<nav class=\"ref-crumbs\" aria-label=\"Breadcrumb\"><a href=\"[href $index]\">[esc $label]</a>"
            if {$sub} { append nav " <span aria-hidden=\"true\">/</span> <a href=\"../\">[esc [get $e name]]</a>" }
            append nav "</nav>"
            set tags [etag $t]
            if {[has $t capability]} { append tags "<span class=\"ref-tag ref-cap\">[esc [get $t capability]]</span>" }
            set syn {}
            foreach l [get $t synopsis] { lappend syn [synopsis_html $l] }
            set body [list $nav "<h1><code>[esc $title]</code>$tags</h1>" \
                "<p class=\"ref-lead\">[inline [get $t summary]]</p>" \
                "<pre class=\"ref-syn\"><code>[join $syn "\n"]</code></pre>" \
                "<h2 id=\"description\">Description</h2>" [blocks [get $t description]]]
            if {!$sub && [llength [get $e subs]]} {
                set rows {}
                foreach x [subs $e] {
                    set tg [etag $x]
                    append rows "<tr><td><a href=\"[slug [get $x name]]/\"><code>[esc [shown [get $x full]]]</code></a></td><td>[inline [get $x summary]][expr {$tg eq "" ? "" : " $tg"}]</td></tr>"
                }
                set heading [expr {$kind eq "widget" ? "Widget commands" : "Subcommands"}]
                set col [expr {$kind eq "widget" ? "Command" : "Subcommand"}]
                lappend body "<h2 id=\"subcommands\">$heading</h2><div class=\"table\"><table class=\"ref-subs\"><thead><tr><th>$col</th><th>Description</th></tr></thead><tbody>$rows</tbody></table></div>"
            }
            lappend body [arguments_html $t] [options_html $t [expr {$kind eq "widget" && !$sub}]]
            if {$kind eq "widget" && !$sub} { lappend body [widget_html $e] }
            if {[has $t returns]} {
                set r [get $t returns]
                if {[string length $r] <= 160 && ![string match "*\n*" $r]} {
                    lappend body "<p id=\"returns\" class=\"ref-returns\"><span>Returns</span> [inline $r]</p>"
                } else {
                    lappend body "<h2 id=\"returns\">Returns</h2>[blocks $r]"
                }
            }
            set pre [setup_html $e]
            if {[llength [get $t examples]]} { lappend body "<h2 id=\"examples\">Examples</h2>$pre[examples_html [get $t examples] example]" }
            if {[llength [get $t errors]]} {
                lappend body "<h2 id=\"errors\">Errors</h2>[examples_html [get $t errors] error]"
            } elseif {[has $t noerrors]} {
                lappend body "<h2 id=\"errors\">Errors</h2>[blocks [get $t noerrors]]"
            }
            lappend body [list_section "Tcl 8.6 and Tcl 9.1" releases [get $t release]]
            lappend body [list_section "Differences from Tcl" differences [get $t difference]]
            lappend body "<h2 id=\"facts\">Facts</h2>[facts_html $t $e]"
            if {!$sub && [has $e page]} {
                lappend body "<p>The full page: <a href=\"[href [get $e page]]\">[esc [get $e name]]</a>.</p>"
            }
            if {[llength [get $t see]]} {
                set lis {}
                foreach s [get $t see] { append lis "<li><a href=\"[href cmd:$s]\"><code>[esc [shown $s]]</code></a></li>" }
                lappend body "<h2 id=\"see-also\">See also</h2><ul class=\"ref-see\">$lis</ul>"
            }
            set parts {}
            foreach b $body { if {$b ne ""} { lappend parts $b } }
            lappend out [jobj page [jstr $page] title [jstr $title] description [jstr $desc] \
                head [jstr [jsonld $site$page $title $desc $crumbs]] body [jstr [join $parts "\n"]]]
        }
    }
    return [jlist $out]
}

# ---------------------------------------------------------------------------
# legacy: the shape of tools/reference.py (ztcl).

# The summary of an item for the shell table. An item with `ztcl` starts
# with the mark, so the first sentence that the shell shows has it.
proc refdoc::ztsummary {id} {
    if {[has $id ztcl]} { return "ztcl only, since [get $id ztcl]: [get $id summary]" }
    return [get $id summary]
}

proc refdoc::legacy {} {
    set out {}
    foreach e [loadall] {
        set subs {}
        foreach s [subs $e] {
            set tail [expr {[has $s tcl] ? " Tcl [get $s tcl] only." : ""}]
            set first [split [lindex [get $s synopsis] 0]]
            foreach syn [get $s synopsis] {
                # A form with an option of its own gets the summary of that
                # option: `string length -grapheme STRING`.
                set summary [ztsummary $s]
                foreach o [get $s options] {
                    if {[get $o name] in [split $syn] && [get $o name] ni $first} {
                        set summary [ztsummary $o]
                        if {![has $o ztcl] && [has $s ztcl]} { set summary "ztcl only, since [get $s ztcl]: $summary" }
                        break
                    }
                }
                lappend subs "$syn | $summary$tail"
            }
        }
        set opts {}
        foreach o [get $e options] {
            lappend opts "[get $o name][expr {[has $o value] ? " [get $o value]" : ""}] | [ztsummary $o]"
        }
        set ex {}
        set err {}
        foreach t [list $e {*}[get $e subs]] {
            foreach x [get $t examples] {
                if {[string first "\n" [dict get $x code]] < 0 && ![dict exists $x output] && ![dict exists $x tcl]} {
                    lappend ex "[dict get $x code] => [dict get $x result]"
                }
            }
            foreach x [get $t errors] {
                if {[string first "\n" [dict get $x code]] < 0 && ![dict exists $x tcl]} {
                    lappend err "[dict get $x code] | [dict get $x message]"
                }
            }
        }
        set fields [list name [jstr [get $e name]] area [jstr [get $e area]] file [jstr [get $e file]] \
            syn [jstrs [get $e synopsis]] does [jstr [get $e summary]]]
        foreach {k v} [list sub $subs opt $opts ex $ex err $err diff [get $e difference]] {
            if {[llength $v]} { lappend fields $k [jstrs $v] }
        }
        foreach {k key} {cap capability cost cost page page tcl tcl ztcl ztcl} {
            if {[has $e $key]} { lappend fields $k [jstr [get $e $key]] }
        }
        if {[llength [get $e flags]]} { lappend fields flags [jstr [join [get $e flags]]] }
        if {[llength [get $e names]]} { lappend fields names [jstrs [list [join [get $e names]]]] }
        lappend out [jobj {*}$fields]
    }
    return [jlist $out]
}

# ---------------------------------------------------------------------------
# convert: a text entry of docs/reference/AREA.txt to SLUG.tcl.

# A word of a .tcl entry for one text: in braces when the text reads the
# same there, else in quotes with escapes.
proc refdoc::word {text} {
    if {[regexp {^[A-Za-z0-9_.:/%+=,@-]+$} $text]} { return $text }
    if {$text ne "" && [info complete "list {$text}"] && ![regexp {\\|\n|^\s|\s$|[\x00-\x1f]} $text]} {
        return "{$text}"
    }
    if {$text eq ""} { return "{}" }
    set out [string map {\\ \\\\ \" \\\" $ \\$ [ \\[ ] \\] \{ \\\{ \} \\\} \n \\n \t \\t} $text]
    return "\"$out\""
}

# A block of prose or code: in braces when it reads the same there, and
# indented when it has more than one line.
proc refdoc::para {text indent} {
    if {![info complete "list {$text}"] || [string match {*\\} $text] || [string first "\\\n" $text] >= 0} {
        return [word $text]
    }
    if {[string first "\n" $text] < 0} { return "{$text}" }
    set pad [string repeat " " [expr {$indent + 4}]]
    set lines {}
    foreach l [split $text "\n"] { lappend lines [expr {$l eq "" ? "" : "$pad$l"}] }
    return "{\n[join $lines "\n"]\n[string repeat " " $indent]}"
}

# The first sentence of a text: up to the first period, question mark,
# or exclamation mark that has a space and a capital letter or a
# backtick after it.
proc refdoc::first_sentence {text} {
    if {[regexp -indices {[.!?] [A-Z`]} $text m]} {
        return [string range $text 0 [lindex $m 0]]
    }
    return $text
}

proc refdoc::split_sub {line} {
    set i [string first " | " $line]
    if {$i < 0} { return [list [string trim $line] ""] }
    return [list [string trim [string range $line 0 $i-1]] [string trim [string range $line $i+3 end]]]
}

# The entries of the text files: each a dict of key and a list of values.
proc refdoc::text_entries {} {
    variable folder
    set out {}
    foreach path [lsort [glob -nocomplain -directory $folder *.txt]] {
        set n 0
        set cur ""
        foreach line [split [readfile $path] "\n"] {
            incr n
            if {[string trim $line] eq "" || [string match "#*" $line]} continue
            if {[string match "== *" $line]} {
                if {$cur ne ""} { lappend out $cur }
                set cur [dict create name [string trim [string range $line 3 end]] file $path line $n area [file rootname [file tail $path]]]
                continue
            }
            set i [string first ": " $line]
            if {$i < 0 || $cur eq ""} { error "[file tail $path]:$n: a line is not `key: value`" }
            dict lappend cur [string range $line 0 $i-1] [string trim [string range $line $i+2 end]]
        }
        if {$cur ne ""} { lappend out $cur }
    }
    return $out
}

proc refdoc::convert {runner name {remove 0}} {
    variable folder
    set e ""
    foreach x [text_entries] { if {[dict get $x name] eq $name} { set e $x } }
    if {$e eq ""} { puts "no entry $name in docs/reference/*.txt"; return 1 }
    set v [lambda1 $e]
    set out [list "# Converted by tools/refdoc.tcl convert from [file tail [dict get $e file]]." ""]
    lappend out "command [word $name] \{"
    set does [lindex [{*}$v does] 0]
    lappend out "    area [word [dict get $e area]]" "    since TODO"
    foreach s [{*}$v syn] { lappend out "    synopsis [word $s]" }
    lappend out "    summary [word [first_sentence $does]]" "    description [para $does 4]"
    foreach {k key} {tcl tcl cap capability cost cost page page} {
        foreach x [{*}$v $k] { lappend out "    $key [para $x 4]" }
    }
    foreach x [{*}$v flags] { lappend out "    flags [word $x]" }
    foreach x [{*}$v names] { lappend out "    names [word $x]" }
    foreach x [{*}$v diff] { lappend out "    difference [para $x 4]" }
    foreach o [{*}$v opt] {
        lassign [split_sub $o] flag text
        set value [join [lrange [split $flag] 1 end]]
        lappend out "    option [word [lindex [split $flag] 0]] \{"
        if {$value ne ""} { lappend out "        value [word $value]" }
        lappend out "        type TODO" "        summary [word [first_sentence $text]]" "        description [para $text 8]" "    \}"
    }
    foreach x [{*}$v ex] {
        if {[regexp {^(.*?) =>(?: (.*))?$} $x -> code result]} {
            lappend out "    example [para [string trim $code] 4] [word $result]"
        } else {
            lappend out "    example [para [string trim $x] 4] TODO"
        }
    }
    set rel [lindex [concat [{*}$v tcl] [releases]] 0]
    set flags [split [join [{*}$v flags]]]
    foreach x [{*}$v err] {
        lassign [split_sub $x] code msg
        set r [lindex [dict get [settings] release] [lsearch -exact [releases] $rel]]
        if {$r eq ""} { set r [dict create name {} flags {}] }
        set g [lindex [lindex [run $runner $flags $r [list [list "" error [dict create code $code]]]] 1] 0]
        lappend out "    error [para $code 4] [word $msg] [word [lindex $g 3]]"
    }
    set groups {}
    foreach line [{*}$v sub] {
        lassign [split_sub $line] syn text
        set words [split $syn]
        # A subcommand of a module has no command name in front.
        set key [expr {[llength $words] > 1 && [lindex $words 0] eq $name ? [lindex $words 1] : [lindex $words 0]}]
        dict lappend groups $key [list $syn $text]
    }
    dict for {key lines} $groups {
        lappend out "    subcommand [word $key] \{"
        set texts {}
        set tcl ""
        set n 0
        foreach l $lines {
            lassign $l syn text
            lappend out "        synopsis [word $syn]"
            if {[regexp {^(.*?)\s*Tcl (9\.1|8\.6) only\.$} $text -> text tcl]} {}
            lappend texts [expr {[incr n] == 1 ? $text : "`$syn`: $text"}]
        }
        lappend out "        summary [word [first_sentence [lindex $texts 0]]]"
        lappend out "        description [para [join $texts "\n\n"] 8]"
        if {$tcl ne ""} { lappend out "        tcl [word $tcl]" }
        lappend out "    \}"
    }
    lappend out "\}"
    set path [file join $folder "[slug $name].tcl"]
    writefile $path "[join $out "\n"]\n"
    # Each text of the old entry must be in the new one.
    set id [loadfile $path]
    set have [join [texts $id] "\n"]
    set lost {}
    dict for {k vals} $e {
        if {$k in {name file line area}} continue
        foreach val $vals {
            if {$k eq "opt"} {
                # The flag and the placeholder of its value are two words.
                lassign [split_sub $val] flag text
                set parts [list {*}[split $flag] $text]
            } elseif {$k in {sub err}} {
                set parts [split_sub $val]
            } elseif {$k eq "ex"} {
                if {![regexp {^(.*?) =>(?: (.*))?$} $val -> c r]} { set c $val; set r "" }
                set parts [list [string trim $c] $r]
            } else {
                set parts [list $val]
            }
            foreach p $parts {
                set p [regsub {\s*Tcl (9\.1|8\.6) only\.$} $p ""]
                foreach w [expr {$k in {flags names} ? [split $p] : [list $p]}] {
                    if {$w ne "" && [string first $w $have] < 0} { lappend lost $w }
                }
            }
        }
    }
    foreach l $lost { puts "LOST: $l" }
    if {[llength $lost]} { return 1 }
    puts "wrote docs/reference/[file tail $path]: each fact of the old entry is in it"
    if {$remove} {
        set src [dict get $e file]
        set lines [split [readfile $src] "\n"]
        set start [expr {[dict get $e line] - 1}]
        set end [expr {$start + 1}]
        while {$end < [llength $lines] && ![string match "== *" [lindex $lines $end]]} { incr end }
        while {$end > $start + 1 && [string trim [lindex $lines $end-1]] eq ""} { incr end -1 }
        set lines [lreplace $lines $start $end-1]
        while {$start > 0 && $start < [llength $lines] && [string trim [lindex $lines $start]] eq "" && [string trim [lindex $lines $start-1]] eq ""} {
            set lines [lreplace $lines $start $start]
        }
        writefile $src [join $lines "\n"]
        puts "removed $name from [file tail $src]"
    }
    return 0
}

# Each text of a node and of the nodes in it, one item for each value.
proc refdoc::texts {id} {
    variable N
    set out {}
    dict for {k v} $N($id) {
        switch -- $k {
            subs - options - args { foreach c $v { lappend out {*}[texts $c] } }
            examples - errors - choices { foreach x $v { lappend out {*}[dict values $x] } }
            synopsis - release - difference - see - names - flags - values { lappend out {*}$v }
            default { lappend out $v }
        }
    }
    return $out
}

# The values of one key of a text entry, or an empty list.
proc refdoc::lambda1 {e} {
    return [list apply {{e k} { expr {[dict exists $e $k] ? [dict get $e $k] : {}} }} $e]
}

# ---------------------------------------------------------------------------
# selftest: a file of an entry cannot run a command.

proc refdoc::selftest {} {
    variable root
    file mkdir [file join $root zig-out]
    set path [file join $root zig-out refdoc-selftest.tcl]
    set fails 0
    set bad {
        exec {command x { summary [exec cmd.exe /c echo hi] }}
        open {command x { summary [open secret.txt] }}
        source {source evil.tcl}
        set {set x 1}
        puts {puts hi}
        namespace {::tcl::mathfunc::abs -1}
        nested {command x { subcommand y { description [file delete x] } }}
    }
    foreach {what script} $bad {
        writefile $path $script
        variable N
        if {[catch {loadfile $path} msg]} {
            if {[string match "*invalid command name*" $msg]} {
                puts "ok a file that calls $what fails: $msg"
            } else {
                puts "FAIL a file that calls $what fails with another error: $msg"
                incr fails
            }
        } else {
            puts "FAIL a file that calls $what loads"
            incr fails
        }
        file delete $path
    }
    writefile $path {command x { summary {A command.}; example {x} {} }}
    if {[catch {loadfile $path} id]} {
        puts "FAIL a file of declarations does not load: $id"
        incr fails
    } else {
        puts "ok a file of declarations loads"
    }
    file delete $path
    # A link of the text to a Markdown file or up with ../ stops the site
    # build: lint names it. A page of the site, a link of the web, and a
    # link in backquotes pass.
    foreach {what text want} {
        "a Markdown file" {See [it](../modules/wasm.md#components).} 1
        "a path up" {See [it](../modules/wasm/).} 1
        "a page of the site" {See [it](modules/wasm/#components).} 0
        "the web" {See [it](https://example.org/a.md).} 0
        "code" {Write `[it](pad.md)` in Markdown.} 0
    } {
        writefile $path [list command x "summary {A command.}\ndescription [list $text]"]
        set got [llength [lsearch -all [lint_node [loadfile $path] x] "*names a file*"]]
        if {$got == $want} {
            puts "ok lint and a link to $what: $want"
        } else {
            puts "FAIL lint and a link to $what: $got problems, and $want is right"
            incr fails
        }
        file delete $path
    }
    # The order of the lists of commands (tools/docs/name-order.tcl).
    set want {string string::is String::x ztcl::wasm ztcl::wasm::host ztcl::Watch}
    set got [nameorder [concat {*}[lmap n [lreverse $want] { list $n $n }]]]
    if {$got eq $want} {
        puts "ok the order of the names"
    } else {
        puts "FAIL the order of the names: $got"
        incr fails
    }
    # A release comes after each of its betas, and beta.30 after beta.4.
    foreach {a b want} {
        1.0.0-beta.30 1.0.0-beta.29 1  1.0.0-beta.4 1.0.0-beta.30 -1
        1.0.0 1.0.0-beta.29 1  1.0.0-beta.29 1.0.0-beta.29 0  1.0.0-beta.9 1.0.0-alpha.12 1
    } {
        if {[vcompare $a $b] == $want} {
            puts "ok $a against $b is $want"
        } else {
            puts "FAIL $a against $b is [vcompare $a $b], and $want is right"
            incr fails
        }
    }
    return [expr {$fails ? 1 : 0}]
}

# The command tables of the pages of the modules (docs/modules/*.md) and
# the table of docs/extensions.md. A page marks the place of a table with
# two lines that Markdown shows as nothing (link reference definitions;
# an HTML comment is a directive of Flight Manual before a code block):
#
#   [//]: # (commands ztcl::pdf)
#   [//]: # (end commands)
#
# The tables are not in git (ztcl#2365). `tables FILE` writes them as a
# JSON object: the key `commands NAME` has the table of the entry NAME,
# with a row for each subcommand (its synopsis, as a link to its page of
# the reference, and its summary), and the key `extensions` has the
# table of docs/extensions.md. tools/docs/site.tcl writes the file, and
# the plugin of the site puts each table between its lines. So the table
# of a page and the reference never differ. `tables -check` writes
# nothing: it fails when a page names an entry that the reference does
# not have, when a line has no end line, or when the page of a module
# with an entry in the reference has no lines of a table.

# The rows of the table of docs/extensions.md: each item with a `ztcl`
# word, as a link to its page, with its first release and its summary.
proc refdoc::extension_rows {} {
    set site [dict get [settings] site][dict get [settings] prefix]
    set rows "| Item | Since | What it does |\n|---|---|---|\n"
    set n 0
    foreach e [loadall] {
        foreach t [list $e {*}[subs $e]] {
            set url $site[slug [get $e name]]/
            if {$t ne $e} { append url [slug [get $t name]]/ }
            if {[has $t ztcl]} {
                set sum [join [regexp -all -inline {\S+} [get $t summary]] " "]
                append rows "| \[`[shown [get $t full]]`\]($url) | [get $t ztcl] | [string map {| \\|} $sum] |\n"
                incr n
            }
            foreach o [get $t options] {
                if {![has $o ztcl]} continue
                set sum [join [regexp -all -inline {\S+} [get $o summary]] " "]
                append rows "| \[`[shown [get $t full]] [get $o name]`\]($url#[get $o name]) | [get $o ztcl] | [string map {| \\|} $sum] |\n"
                incr n
            }
        }
    }
    return $rows
}

# The table of the entry `e` with the name `n`.
proc refdoc::table_rows {e n} {
    set site [dict get [settings] site][dict get [settings] prefix]
    set rows "| Command | Description |\n|---|---|\n"
    # A command with no subcommand has one row: the command.
    set items [subs $e]
    if {![llength $items]} { set items [list $e] }
    foreach t $items {
        set syn [lmap l [get $t synopsis] { string cat "`" [string map {| \\|} $l] "`" }]
        set sum [join [regexp -all -inline {\S+} [get $t summary]] " "]
        set url $site[slug $n]/
        if {$t ne $e} { append url [slug [get $t name]]/ }
        append rows "| \[[join $syn " or "]\]($url) | [string map {| \\|} $sum] |\n"
    }
    return $rows
}

proc refdoc::tables {out} {
    set byName [dict create]
    foreach e [loadall] { dict set byName [get $e name] $e }
    set fails 0
    foreach path [lsort [glob -nocomplain docs/modules/*.md docs/extensions.md]] {
        set text [readfile $path]
        # A page of a module with an entry in the reference has its table:
        # docs/modules/wasm-host.md is the page of ztcl::wasm::host.
        set own ztcl::[string map {- ::} [file rootname [file tail $path]]]
        if {[string match docs/modules/* $path] && [dict exists $byName $own] && ![regexp {\[//\]: # \(commands } $text]} {
            puts "$path: no command table of $own: add the lines (commands $own) and (end commands)"
            incr fails
        }
        foreach {all name} [regexp -all -inline -indices {\[//\]: # \(commands (\S+)\)} $text] {
            set n [string range $text {*}$name]
            if {[string first "\[//\]: # (end commands)" $text [lindex $all 1]] < 0} { puts "$path: (commands $n) has no (end commands)"; incr fails }
            if {![dict exists $byName $n]} { puts "$path: no entry $n in the reference"; incr fails }
        }
    }
    set text [readfile docs/extensions.md]
    if {[string first "\[//\]: # (extensions)" $text] < 0 || [string first "\[//\]: # (end extensions)" $text] < 0} {
        puts "docs/extensions.md: no lines (extensions) and (end extensions)"
        incr fails
    }
    if {$fails || $out eq ""} { return [expr {$fails ? 1 : 0}] }
    set items {}
    dict for {n e} $byName { lappend items [jstr "commands $n"]:[jstr [table_rows $e $n]] }
    lappend items [jstr extensions]:[jstr [extension_rows]]
    writefile $out "{[join $items ",\n"]}\n"
    return 0
}

# ---------------------------------------------------------------------------

proc refdoc::main {argv} {
    set usage "usage: refdoc.tcl lint | tables -check|FILE | check RUNNER ?NAME ...? | pages FILE | looks FILE | widgets FILE | legacy FILE | convert RUNNER NAME ?-remove? | selftest"
    set args [lrange $argv 1 end]
    switch -- [lindex $argv 0] {
        lint { return [lint] }
        tables {
            if {[llength $args] != 1} { puts $usage; return 2 }
            return [tables [expr {[lindex $args 0] eq "-check" ? "" : [lindex $args 0]}]]
        }
        check {
            if {![llength $args]} { puts $usage; return 2 }
            return [check [file normalize [lindex $args 0]] [lrange $args 1 end]]
        }
        pages - legacy - looks - widgets {
            if {[llength $args] != 1} { puts $usage; return 2 }
            writefile [lindex $args 0] [[lindex $argv 0]]
            return 0
        }
        convert {
            if {[llength $args] < 2} { puts $usage; return 2 }
            return [convert [file normalize [lindex $args 0]] [lindex $args 1] [expr {"-remove" in $args}]]
        }
        selftest { return [selftest] }
        default { puts $usage; return 2 }
    }
}

# A tool can source this file for the procs, such as
# tools/docs/ports.tcl; then no command runs.
if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {
    if {[catch {refdoc::main $argv} code]} {
        puts "error: $code"
        exit 1
    }
    exit $code
}
