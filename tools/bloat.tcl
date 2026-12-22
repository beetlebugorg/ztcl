# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the dependencies, the size, and the start of the programs against
# ci/bloat.txt. ztcl and ztk share this file (tools/shared.sha256 of ztk).
#
#   tclsh tools/bloat.tcl ?-root DIR? deps
#   tclsh tools/bloat.tcl ?-root DIR? libs FILE...
#   tclsh tools/bloat.tcl ?-root DIR? size VERSION FILE|FOLDER...
#   tclsh tools/bloat.tcl ?-root DIR? start KIND FILE
#
# deps: each package of build.zig.zon has a row with its license and its
#   source, and each C, C++, Objective-C, or assembly file in git is in a
#   folder of the list. A row that matches nothing fails too.
# libs: each dynamic library that a program of Linux or macOS loads at its
#   start has a row `lib load`, and each library that the program names in
#   its data, to open it later, has a row `lib load` or `lib open`.
#   tools/pe-imports.tcl checks a program of Windows.
# size: each file of a release has a budget: the bytes of its row and the
#   margin of the list. The names of the rows have no version: VERSION is
#   the word of the file names that the check leaves out, such as
#   1.0.0-beta.26, or main in a dry run of a branch. A row `note` is a
#   size with no budget: a file over it and the margin prints a line
#   `note`, and the check passes.
# start: the user instructions of one run of FILE with the arguments of
#   the row `run` are at most the count of the row `start KIND` for its CPU,
#   and the margin. The count depends on the program, and a busy machine
#   does not change it. It comes from `perf stat` of Linux; with no counter
#   the check prints a skip.
#
# It builds nothing. It runs in tclsh 8.6 or later, and in ztcl with
# --allow file,channels,exec,env --tclsh. The exit status is 0, 1 when a
# check fails, or 2 for a wrong use.
#
# The ELF layout is the System V ABI and its 64-bit object format: the
# program headers, PT_INTERP, and the DT_NEEDED entries of PT_DYNAMIC. The
# Mach-O layout is the list of load commands of <mach-o/loader.h>, as the
# manual page Mach-O(5) names it.

namespace eval bloat {
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable bad 0
    variable rows
}

proc bloat::ok {text} {puts "ok   $text"}

proc bloat::FAIL {text} {
    variable bad
    incr bad
    puts "FAIL $text"
}

proc bloat::text {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set d [read $f]
    close $f
    return $d
}

# Reads ci/bloat.txt: rows(KIND) is the list of the rows of a kind, each
# one the words after the kind.
proc bloat::load {} {
    variable root
    variable rows
    array set rows {margin {} package {} csource {} lib {} size {} note {} nosize {} run {} start {}}
    foreach line [split [text [file join $root ci bloat.txt]] \n] {
        set line [string trim $line]
        if {$line eq "" || [string index $line 0] eq "#"} continue
        set rest [lassign $line kind]
        set words [dict create margin 1 package {4 5} csource 1 lib 2 size 2 note 2 nosize 1 run 1 start 3]
        if {![dict exists $words $kind] || [llength $rest] ni [dict get $words $kind]} {
            error "ci/bloat.txt: bad row: $line"
        }
        lappend rows($kind) $rest
    }
    if {[llength $rows(margin)] != 1} {error "ci/bloat.txt needs one row `margin`"}
}

# The limit of a measured number: the number and the margin.
proc bloat::limit {n} {
    variable rows
    expr {$n * (100 + [lindex $rows(margin) 0 0]) / 100}
}

# ---- deps ----------------------------------------------------------------

# The packages of build.zig.zon: a dict of name -> {url lazy}. The url of a
# package with `.path` is its path.
proc bloat::packages {zon} {
    set clean ""
    foreach line [split $zon \n] {
        if {![string match //* [string trimleft $line]]} {append clean $line \n}
    }
    set out [dict create]
    if {![regexp -indices {\.dependencies\s*=\s*\.\{} $clean m]} {return $out}
    set i [expr {[lindex $m 1] + 1}]
    while {[regexp -indices -start $i {\A[\s,]*\.(@"[^"]+"|\w+)\s*=\s*\.\{} $clean m n]} {
        set name [string trim [string range $clean {*}$n] {@"}]
        set from [expr {[lindex $m 1] + 1}]
        # The end of the braces, past each string.
        set depth 1
        set i $from
        while {$depth > 0} {
            if {![regexp -indices -start $i {"(?:[^"\\]|\\.)*"|[\{\}]} $clean t]} {error "build.zig.zon: no end of .$name"}
            set c [string index $clean [lindex $t 0]]
            if {$c eq "\{"} {incr depth} elseif {$c eq "\}"} {incr depth -1}
            set i [expr {[lindex $t 1] + 1}]
        }
        set body [string range $clean $from [expr {$i - 2}]]
        set url ""
        regexp {\.(?:url|path)\s*=\s*"([^"]*)"} $body -> url
        dict set out $name [list $url [regexp {\.lazy\s*=\s*true} $body]]
    }
    return $out
}

proc bloat::deps {} {
    variable root
    variable rows
    set have [packages [text [file join $root build.zig.zon]]]
    set listed {}
    foreach row $rows(package) {
        lassign $row name license source file lazy
        lappend listed $name
        if {![dict exists $have $name]} {
            FAIL "package $name: build.zig.zon does not have it. Remove its row from ci/bloat.txt."
            continue
        }
        lassign [dict get $have $name] url isLazy
        if {[string first $source $url] != 0} {
            FAIL "package $name: its source is $url, and its row in ci/bloat.txt has $source. Read the license of the new source, get the approval of the owner, and change the row."
        } elseif {![file isfile [file join $root $file]]} {
            FAIL "package $name: no file $file. Put the license text of the package there."
        } elseif {$lazy ne "" && !$isLazy} {
            FAIL "package $name: the list has it as an option only. Add `.lazy = true` to it in build.zig.zon."
        } else {
            ok "package $name: $license[expr {$isLazy ? ", an option of the build" : ""}]"
        }
    }
    dict for {name what} $have {
        if {$name ni $listed} {
            FAIL "package $name ([lindex $what 0]) is not in ci/bloat.txt. A dependency needs the approval of the owner. Then add a row: package $name LICENSE SOURCE LICENSE-FILE"
        }
    }
    set files [split [exec git -C $root -c core.quotepath=off ls-files -- *.c *.cc *.cpp *.cxx *.m *.mm *.s *.S] \n]
    foreach row $rows(csource) {set used($row) 0}
    foreach f $files {
        if {$f eq ""} continue
        set hit 0
        foreach row $rows(csource) {
            if {[string match [lindex $row 0] $f]} {incr used($row); set hit 1}
        }
        if {!$hit} {
            FAIL "source $f is not in ci/bloat.txt. Write the code in Zig, or get the approval of the owner and add a row: csource $f"
        }
    }
    foreach row $rows(csource) {
        if {$used($row)} {
            ok "source [lindex $row 0]: files: $used($row)"
        } else {
            FAIL "source [lindex $row 0]: no file. Remove the row from ci/bloat.txt."
        }
    }
}

# ---- libs ----------------------------------------------------------------

proc bloat::at {f offset count} {
    seek $f $offset
    read $f $count
}

# The text up to the first zero byte.
proc bloat::cstr {bytes} {
    set i [string first \0 $bytes]
    expr {$i < 0 ? $bytes : [string range $bytes 0 [expr {$i - 1}]]}
}

# The matches of a regular expression in a part of a file. Each block has
# the last 256 bytes of the block before it, so a name on the edge is whole.
proc bloat::names {f from size re} {
    set out [dict create]
    seek $f $from
    set tail ""
    while {$size > 0} {
        set d [read $f [expr {min($size, 1048576)}]]
        if {$d eq ""} break
        incr size [expr {-[string length $d]}]
        foreach m [regexp -all -inline -- $re $tail$d] {dict set out $m 1}
        set tail [string range $d end-255 end]
    }
    dict keys $out
}

# The short name of a library: the file name, or NAME.framework.
proc bloat::short {path} {
    if {[regexp {([^/]+\.framework)(/|$)} $path -> name]} {return $name}
    file tail $path
}

# The libraries of an ELF file: {load open}.
proc bloat::elf {path f} {
    set h [at $f 0 64]
    binary scan $h @4cucu class data
    if {$class != 2 || $data != 1} {error "$path: not a 64-bit little-endian ELF file"}
    binary scan $h @32wu phoff
    binary scan $h @54susu phsize phnum
    set segs {}
    set dyn {}
    set load {}
    set open {}
    for {set i 0} {$i < $phnum} {incr i} {
        binary scan [at $f [expr {$phoff + $i * $phsize}] 56] iuiuwuwuwuwu type flags off va pa size
        switch -- $type {
            1 {lappend segs [list $va $off $size]}
            2 {set dyn [list $off $size]}
            3 {lappend load [short [cstr [at $f $off $size]]]}
        }
    }
    if {[llength $dyn]} {
        set d [at $f {*}$dyn]
        set needed {}
        set strtab 0
        for {set i 0} {$i + 16 <= [string length $d]} {incr i 16} {
            binary scan $d @${i}wuwu tag value
            if {$tag == 0} break
            if {$tag == 1} {lappend needed $value}
            if {$tag == 5} {set strtab $value}
        }
        foreach s $segs {
            lassign $s va off size
            if {$va <= $strtab && $strtab < $va + $size} {set strtab [expr {$strtab - $va + $off}]; break}
        }
        foreach n $needed {lappend load [cstr [at $f [expr {$strtab + $n}] 256]]}
    }
    # The segments that a run maps, so the debug data does not count.
    foreach s $segs {
        lassign $s va off size
        lappend open {*}[names $f $off $size {lib[A-Za-z0-9_+-][A-Za-z0-9_+.-]*\.so(?:\.[0-9]+)*}]
    }
    list $load $open
}

# The libraries of a Mach-O file: {load open}.
proc bloat::macho {path f} {
    binary scan [at $f 0 32] @16iuiu count size
    set d [at $f 32 $size]
    set load {}
    set i 0
    for {set n 0} {$n < $count} {incr n} {
        binary scan $d @${i}iuiuiu cmd len name
        # LC_LOAD_DYLIB, and its forms weak, reexport, lazy, and upward.
        if {($cmd & 0x7fffffff) in {12 24 31 32 35}} {
            lappend load [short [cstr [string range $d [expr {$i + $name}] [expr {$i + $len - 1}]]]]
        }
        incr i $len
    }
    seek $f 0 end
    set open {}
    foreach p [names $f 0 [tell $f] {/(?:System/Library|usr/lib)/[A-Za-z0-9_+./-]*(?:\.framework/|\.dylib)}] {lappend open [short $p]}
    list $load $open
}

proc bloat::libs {path} {
    variable rows
    variable bad
    set f [open $path rb]
    set code [catch {
        set magic [read $f 4]
        switch -glob -- $magic {
            "\x7fELF" {elf $path $f}
            "\xcf\xfa\xed\xfe" {macho $path $f}
            "MZ*" {list pe}
            default {error "$path: not a program of Linux, macOS, or Windows"}
        }
    } got opts]
    close $f
    if {$code} {return -options $opts $got}
    if {$got eq "pe"} {
        puts "skip $path: tools/pe-imports.tcl checks a program of Windows"
        return
    }
    lassign $got load open
    set before $bad
    foreach {kinds list what} [list load $load "loads at the start" {load open} $open "is a library that the program names"] {
        foreach lib [lsort -unique $list] {
            if {$what ne "loads at the start" && $lib in $load} continue
            set hit 0
            foreach row $rows(lib) {
                if {[lindex $row 0] in $kinds && [string match [lindex $row 1] $lib]} {set hit 1; break}
            }
            if {!$hit} {
                FAIL "$path: $lib $what, and ci/bloat.txt does not have it. Remove the use, or get the approval of the owner and add a row: lib [lindex $kinds end] $lib"
            }
        }
    }
    if {$bad == $before} {
        ok "$path: libraries at the start: [llength [lsort -unique $load]], named in the program: [llength [lsort -unique $open]], each in the list"
    }
}

# ---- size ----------------------------------------------------------------

proc bloat::size {version path} {
    variable rows
    if {[file isdirectory $path]} {
        foreach f [lsort [glob -nocomplain -types f -directory $path *]] {size $version $f}
        return
    }
    # The name with no version: -VERSION before a - or a dot.
    set name [file tail $path]
    foreach end {- .} {
        set i [string first -$version$end $name]
        if {$i >= 0} {
            set name [string replace $name $i [expr {$i + [string length $version]}]]
            break
        }
    }
    foreach row $rows(nosize) {
        if {[string match [lindex $row 0] $name]} return
    }
    set have [file size $path]
    foreach row $rows(note) {
        lassign $row glob measured
        if {![string match $glob $name]} continue
        set of "$have bytes, $measured in the list, with no budget"
        if {$have > [limit $measured]} {
            puts "note $name: $of. It grew more than [lindex $rows(margin) 0 0] %. To follow the growth from here, put the new size in ci/bloat.txt: note $glob $have"
        } else {
            ok "$name: $of"
        }
        return
    }
    foreach row $rows(size) {
        lassign $row glob measured
        if {![string match $glob $name]} continue
        set most [limit $measured]
        set of "$have bytes, budget $most ($measured and [lindex $rows(margin) 0 0] %)"
        if {$have > $most} {
            FAIL "$name: $of. Find what grew. When the growth is a decision, put the new size in ci/bloat.txt with the reason in the commit: size $glob $have"
        } else {
            ok "$name: $of"
        }
        return
    }
    FAIL "$name: $have bytes, and ci/bloat.txt has no budget for it. Add a row: size $name $have"
}

# ---- start ---------------------------------------------------------------

# The CPU of a program of Linux, or "".
proc bloat::cpu {path} {
    set f [open $path rb]
    set h [read $f 20]
    close $f
    if {[string range $h 0 3] ne "\x7fELF"} {return ""}
    binary scan $h @18su m
    switch -- $m {62 {return x86_64} 183 {return aarch64} default {return ""}}
}

# The user instructions of one run of a program, or 0. The environment is
# empty: its size and the settings of the user change the count.
proc bloat::count {args} {
    set out [exec env -i sh -c {p=$1; shift; exec "$p" stat -x, -e instructions:u -- "$@" 2>&1 >/dev/null} \
        sh [lindex [auto_execok perf] 0] {*}$args]
    set sum 0
    # A CPU with two types of cores gives a line for each type.
    foreach line [split $out \n] {
        if {[regexp {^([0-9]+),[^,]*,[^,]*instructions} $line -> n]} {incr sum $n}
    }
    return $sum
}

proc bloat::start {kind path} {
    variable root
    variable rows
    set cpu [cpu $path]
    set want ""
    set kinds {}
    foreach row $rows(start) {
        lappend kinds [lindex $row 0]
        if {[lrange $row 0 1] eq [list $kind $cpu]} {set want [lindex $row 2]}
    }
    if {$kind ni $kinds} {error "ci/bloat.txt has no row `start $kind`"}
    if {[llength $rows(run)] != 1} {error "ci/bloat.txt needs one row `run`"}
    if {$want eq ""} {
        puts "skip start $kind: ci/bloat.txt has no count for this program"
        return
    }
    if {[catch {count true} n] || $n == 0} {
        puts "skip start $kind: no perf, or no counter of instructions on this machine"
        return
    }
    set here [pwd]
    set path [file normalize $path]
    set least 0
    cd $root
    set code [catch {
        # The least of 3 runs.
        for {set i 0} {$i < 3} {incr i} {
            set n [count $path {*}[lindex $rows(run) 0 0]]
            if {$n == 0} {error "perf gave no count"}
            if {$least == 0 || $n < $least} {set least $n}
        }
    } message]
    cd $here
    if {$code} {
        FAIL "start $kind: the program or perf failed: $message"
        return
    }
    set most [limit $want]
    set of "$least instructions, limit $most ($want and [lindex $rows(margin) 0 0] %)"
    if {$least > $most} {
        FAIL "start $kind: $of. Find what the start does more (perf record -e instructions:u). When it is a decision, put the new count in ci/bloat.txt with the reason in the commit: start $kind $cpu $least"
    } else {
        ok "start $kind: $of"
    }
}

proc bloat::main {argv} {
    variable root
    variable bad
    if {[lindex $argv 0] eq "-root"} {
        set root [file normalize [lindex $argv 1]]
        set argv [lrange $argv 2 end]
    }
    set args [lassign $argv cmd]
    set n [llength $args]
    if {!(($cmd eq "deps" && $n == 0) || ($cmd eq "libs" && $n > 0) || ($cmd eq "size" && $n > 1) || ($cmd eq "start" && $n == 2))} {
        puts stderr "usage: tools/bloat.tcl ?-root DIR? deps | libs FILE... | size VERSION FILE|FOLDER... | start KIND FILE"
        return 2
    }
    if {[catch {
        load
        switch -- $cmd {
            deps {deps}
            libs {foreach f $args {libs $f}}
            size {foreach f [lrange $args 1 end] {size [lindex $args 0] $f}}
            start {start {*}$args}
        }
    } message]} {FAIL $message}
    return [expr {$bad ? 1 : 0}]
}

exit [bloat::main $argv]
