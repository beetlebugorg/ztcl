# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev queue: the queue of each worker as data (ztcl#2408). A worker
# always has a now item and a next item, so that no one waits on a gate.
#
#   ./dev queue                       one line for each worker
#   ./dev queue add WORKER ITEM...    put items at the end of the queue
#   ./dev queue first WORKER ITEM...  put items before the now item
#   ./dev queue done WORKER           the now item is done: the next one
#                                     becomes the now item
#   ./dev queue drop WORKER ITEM      take an item out of the queue
#   ./dev queue worker NAME ?-session ID? ?-remove?
#                                     add, change, or remove a worker
#   ./dev queue note WORKER TEXT      the state of the work, in one line
#   ./dev queue short                 the workers with fewer than 2 items
#   ./dev queue sync                  each now item whose issue is closed
#                                     is done (needs gh)
#
# An item is an issue, such as ztk#2374 or ztcl#2383, with optional words
# after it. The file WORK/queue.tcl of the settings of the lander holds a
# dict: worker -> {session ID items {ITEM...} note TEXT at HH:MM}. The
# first item is the now item. Each change writes a line QUEUE to the
# events log.

namespace eval dev::queue {}

proc dev::queue::store {} { dev::lander::workFile queue.tcl }

proc dev::queue::load {} {
    set f [store]
    if {![file exists $f]} { return [dict create] }
    set q [string trim [dev::read $f]]
    if {[catch {dict size $q}]} { dev::fail "queue: $f is not a dict" }
    return $q
}

proc dev::queue::save {q} {
    set out ""
    foreach w [lsort [dict keys $q]] { append out [list $w [dict get $q $w]] \n }
    dev::write [store] $out
}

proc dev::queue::worker {q w} {
    if {![dict exists $q $w]} { dev::fail "queue: no worker $w (./dev queue worker $w)" }
    dict get $q $w
}

# Writes the record of worker `w` with its new items, logs, and saves.
proc dev::queue::change {q w rec what} {
    dict set rec at [clock format [clock seconds] -format %H:%M]
    dict set q $w $rec
    save $q
    dev::lander::event QUEUE $w $what
    return $q
}

# The repository and the number of an item: {ztk 2374}, else {}.
proc dev::queue::issueOf {item} {
    if {[regexp {^([A-Za-z0-9_.-]+)#([0-9]+)} [lindex $item 0] -> repo n]} { return [list $repo $n] }
    return {}
}

# One line for a worker: name, now, next, the count of the rest, the note.
proc dev::queue::line {w rec} {
    set items [dict get $rec items]
    set now [expr {[llength $items] ? [lindex $items 0] : "-"}]
    set next [expr {[llength $items] > 1 ? [lindex $items 1] : "-"}]
    set more [if {[llength $items] > 2} {string cat " +" [expr {[llength $items] - 2}]}]
    set note [dict get $rec note]
    format "%-16s now %-14s next %-14s%s%s" $w $now $next $more [expr {$note eq "" ? "" : "  | $note"}]
}

dev::command queue {
    The queue of each worker: the now item and the next items.
}

dev::sub queue "" {
    One line for each worker: the now item, the next item, and the note.
} {
    -json flag "the dict of the file"
} {
    set q [dev::queue::load]
    if {$json} { puts $q; return }
    dict for {w rec} $q { puts [dev::queue::line $w $rec] }
}

dev::sub queue worker {
    Add a worker, change its session, or remove it.
} {
    name "" "the name of the worker, such as cloud-worker1"
    -session "" "the id of the session of the worker"
    -remove flag "remove the worker and its queue"
} {
    set q [dev::queue::load]
    if {$remove} {
        dev::queue::worker $q $name
        dict unset q $name
        dev::queue::save $q
        dev::lander::event QUEUE $name "removed"
        return
    }
    set rec [expr {[dict exists $q $name] ? [dict get $q $name] : [dict create session "" items {} note "" at ""]}]
    if {$session ne ""} { dict set rec session $session }
    dev::queue::change $q $name $rec "worker [dict get $rec session]"
}

dev::sub queue add {
    Put items at the end of the queue of a worker.
} {
    name "" "the worker"
    items... "" "the items, such as ztk#2374"
} {
    set q [dev::queue::load]
    set rec [dev::queue::worker $q $name]
    dict lappend rec items {*}$items
    dev::queue::change $q $name $rec "add [join $items {, }]"
    puts [dev::queue::line $name [dict get [dev::queue::load] $name]]
}

dev::sub queue first {
    Put items before the now item of a worker: the first becomes the now item.
    An item that is in the queue already moves; it does not get a copy.
} {
    name "" "the worker"
    items... "" "the items"
} {
    set q [dev::queue::load]
    set rec [dev::queue::worker $q $name]
    set rest [lmap i [dict get $rec items] {expr {$i in $items ? [continue] : $i}}]
    dict set rec items [concat $items $rest]
    dev::queue::change $q $name $rec "first [join $items {, }]"
    puts [dev::queue::line $name [dict get [dev::queue::load] $name]]
}

dev::sub queue done {
    The now item of a worker is done: the next item becomes the now item.
} {
    name "" "the worker"
} {
    set q [dev::queue::load]
    set rec [dev::queue::worker $q $name]
    set items [dict get $rec items]
    if {![llength $items]} { dev::fail "queue: $name has no now item" }
    dict set rec items [lrange $items 1 end]
    dict set rec note ""
    dev::queue::change $q $name $rec "done [lindex $items 0]"
    puts [dev::queue::line $name [dict get [dev::queue::load] $name]]
}

dev::sub queue drop {
    Take an item out of the queue of a worker.
} {
    name "" "the worker"
    item "" "the item, or its issue, such as ztk#2374"
} {
    set q [dev::queue::load]
    set rec [dev::queue::worker $q $name]
    set items [dict get $rec items]
    set at [lsearch -exact [lmap i $items {lindex $i 0}] [lindex $item 0]]
    if {$at < 0} { dev::fail "queue: $name has no item $item" }
    dict set rec items [lreplace $items $at $at]
    dev::queue::change $q $name $rec "drop [lindex $items $at]"
}

dev::sub queue note {
    The state of the work of a worker, in one line.
} {
    name "" "the worker"
    text... "" "the words of the note"
} {
    set q [dev::queue::load]
    set rec [dev::queue::worker $q $name]
    dict set rec note [join $text " "]
    dev::queue::change $q $name $rec "note [dict get $rec note]"
}

dev::sub queue short {
    The workers with fewer than two items: each needs work. Exit code 1
    when there is one.
} {
} {
    set n 0
    dict for {w rec} [dev::queue::load] {
        if {[llength [dict get $rec items]] < 2} {
            puts [dev::queue::line $w $rec]
            incr n
        }
    }
    if {$n} { dev::fail "queue: $n workers need items" }
}

dev::sub queue sync {
    Each now item whose issue is closed on GitHub is done. The owner of
    the repository comes from the settings of the lander, else
    beetlebugorg.
} {
    -dry flag "print the changes only"
} {
    set q [dev::queue::load]
    dict for {w rec} $q {
        while {[llength [dict get $rec items]]} {
            set item [lindex [dict get $rec items] 0]
            set is [dev::queue::issueOf $item]
            if {![llength $is]} break
            lassign $is repo n
            set slug beetlebugorg/$repo
            catch {set slug [dev::lander::slug $repo]}
            if {[catch {exec gh issue view $n -R $slug --json state -q .state 2>@1} state]} break
            if {[string trim $state] ne "CLOSED"} break
            if {$dry} { puts "dry: $w done $item (closed)"; break }
            dict set rec items [lrange [dict get $rec items] 1 end]
            set q [dev::queue::change $q $w $rec "done $item (closed)"]
        }
    }
}
