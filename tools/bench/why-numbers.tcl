# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the tables of the sizes, the start times, and the memory of the
# pages of docs/why/.
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock,env --tclsh tools/bench/why-numbers.tcl ?--ztcl PATH? ?--wasm FILE? ?--runs N? ?--write? ?--check? TABLE ...
#
# TABLE is one of these names:
#
#   onefile-size  the size of a program of one file that prints "hi":
#                 `ztcl build`, `ztcl build --strip`, and the tools of
#                 other languages that are on the PATH
#   edge-start    the time to the first byte of the output, the time to
#                 the exit, and the peak memory of a program that prints
#                 "hi", in ztcl and in each runtime on the PATH
#   browser-size  the bytes of ztcl.wasm, as it is and with gzip -9
#   embed-interp  the time and the memory of a fresh interpreter in a Zig
#                 program (bench/interp_cost.zig)
#
# The tool prints each table. --write puts it in each page of docs/why/
# between the lines `[//]: # (numbers TABLE)` and `[//]: # (end numbers)`.
# These lines show nothing in Markdown. An HTML comment does not work
# there: the site takes a comment line as a directive of the next code
# block.
#
# --check makes the forms of the size tables again and compares them with
# the pages: a size that differs by more than 1 % is a failure. A row of
# the page whose tool is not on the PATH has no check. The times and the
# memory change with the machine, so --check skips those tables.
#
# --wasm FILE gives the ztcl.wasm of browser-size, such as the one of the
# npm package. The default is zig-out/lib/ztcl.wasm, which the tool
# builds when it is not there.
#
# --ztcl PATH measures another `ztcl` program than the one that runs the
# tool. `ztcl build --strip`, the launcher, and embed-interp need Zig.
#
# A time is the median of N runs (--runs, 20 by default), after 2 runs
# that do not count. tools/bench/why-launch.zig starts each run and reads
# the peak memory of the process, so the memory of this tool is not in
# it. A runtime that a version manager starts through a shim gives its
# own path first, so the time has no shim in it. The tool downloads no
# runtime: a table has only the rows of the programs on the PATH, each
# with the version that the program prints.
#
# The exit code is 1 when a build, a run, or a check fails, and 2 for a
# wrong option.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib measure.tcl]
source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]

namespace eval why {
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    variable tables {onefile-size edge-start browser-size embed-interp}
    # The tables of sizes, which --check compares.
    variable sizes {onefile-size browser-size}
    variable ztcl [info nameofexecutable]
    variable wasm ""
    variable runs 20
    variable tmp ""
    # The number of runs that do not count.
    variable warm 2
    # A WebAssembly module that prints "hi", for wasmtime.
    variable wat {(module
  (import "wasi_snapshot_preview1" "fd_write" (func $w (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "\08\00\00\00\03\00\00\00hi\n")
  (func (export "_start") (drop (call $w (i32.const 1) (i32.const 0) (i32.const 1) (i32.const 16)))))
}
}

proc why::usage {} {
    variable tables
    puts stderr "usage: why-numbers.tcl ?--ztcl PATH? ?--wasm FILE? ?--runs N? ?--write? ?--check? TABLE ...\nThe tables: [join $tables {, }]"
    exit 2
}

proc why::die {message} {
    puts stderr "why-numbers: $message"
    finish 1
}

proc why::finish {code} {
    variable tmp
    if {$tmp ne ""} {file delete -force $tmp}
    exit $code
}

# Runs a command in the temp folder and gives its output. A failure ends
# the tool.
proc why::must {what args} {
    variable tmp
    set here [pwd]
    cd $tmp
    lassign [run::go {*}$args] code out
    cd $here
    if {$code} {die "$what failed: [run::tail $out 10]"}
    return $out
}

proc why::put {name text} {
    variable tmp
    set f [open [file join $tmp $name] wb]
    puts -nonewline $f $text
    close $f
}

# True when a program is on the PATH.
proc why::has {name} {expr {[auto_execok $name] ne ""}}

# The version of ztcl: "1.0.0-beta.26" of the line of `ztcl version`.
proc why::ztclVersion {} {
    variable ztcl
    return [lindex [must "ztcl version" $ztcl version] 1]
}

# ---- the machine

proc why::cpu {} {
    switch -- $::tcl_platform(os) {
        Darwin {return [string trim [exec sysctl -n machdep.cpu.brand_string]]}
        default {
            if {![catch {run::read /proc/cpuinfo} text] && [regexp -line {^model name\s*:\s*(.*)$} $text - name]} {
                return [regsub -all {\((?:R|TM)\)|CPU } $name ""]
            }
            return $::tcl_platform(machine)
        }
    }
}

# The load average of the last minute, or "" where the system has none.
proc why::load {} {
    if {![catch {run::read /proc/loadavg} text]} {return [lindex $text 0]}
    if {![catch {exec sysctl -n vm.loadavg} text]} {return [lindex $text 1]}
    return ""
}

# The last line of a table with times.
proc why::machine {load count} {
    set os [string trim [exec uname -s]]
    set release [lindex [split [string trim [exec uname -r]] -] 0]
    set line "[cpu], $os $release, [clock format [clock seconds] -format %Y-%m-%d]."
    if {$load ne ""} {append line " Load average at the start: $load."}
    return "$line $count"
}

# ---- onefile-size

# The rows of the table: a list of the label, the version, and the file.
proc why::onefile-size-rows {} {
    variable ztcl
    variable root
    variable tmp
    put hi.tcl "puts hi\n"
    put hi.js "console.log(\"hi\")\n"
    put go.mod "module hi\n\ngo 1.21\n"
    put hi.go "package main\n\nimport \"fmt\"\n\nfunc main() { fmt.Println(\"hi\") }\n"
    set version [ztclVersion]
    set rows {}
    must "ztcl build --strip" $ztcl build --strip --src $root -o strip hi.tcl
    lappend rows [list "`ztcl build --strip`" "ztcl $version" strip]
    must "ztcl build" $ztcl build -o full hi.tcl
    lappend rows [list "`ztcl build`" "ztcl $version" full]
    if {[has go]} {
        must "go build" go build -trimpath -ldflags "-s -w" -o go-hi hi.go
        lappend rows [list "`go build -ldflags \"-s -w\"`" "Go [string range [lindex [exec go version] 2] 2 end]" go-hi]
    }
    if {[has bun]} {
        must "bun build" bun build --compile --outfile bun-hi hi.js
        lappend rows [list "`bun build --compile`" "Bun [string trim [exec bun --version]]" bun-hi]
    }
    if {[has deno]} {
        must "deno compile" deno compile -o deno-hi hi.js
        lappend rows [list "`deno compile`" "Deno [lindex [exec deno --version] 1]" deno-hi]
    }
    foreach r $rows {
        set f [file join $tmp [lindex $r 2]]
        if {![file exists $f] && [file exists $f.exe]} {set f $f.exe}
        if {[must "the program of [lindex $r 0]" $f] ne "hi"} {die "the program of [lindex $r 0] does not print hi"}
        lappend out [list [lindex $r 0] [lindex $r 1] [file size $f]]
    }
    return $out
}

proc why::onefile-size {} {
    set lines {"| Tool | Version | Bytes |" "|---|---|---:|"}
    foreach r [onefile-size-rows] {
        lassign $r label version size
        lappend lines "| $label | $version | [measure::fmt $size 0] |"
    }
    set os [string trim [exec uname -s]]
    lappend lines "" "Programs for $os on $::tcl_platform(machine), [clock format [clock seconds] -format %Y-%m-%d]."
    return [join $lines \n]
}

# ---- browser-size

# The rows of the table: a list of the label, the version, and the size.
# The version is that of the npm package of the file, or of this source.
proc why::browser-size-rows {} {
    variable root
    variable wasm
    set file $wasm
    if {$file eq ""} {
        set file [file join $root zig-out lib ztcl.wasm]
        if {![file exists $file]} {
            set here [pwd]
            cd $root
            lassign [run::go zig build wasm] code out
            cd $here
            if {$code} {die "zig build wasm failed: [run::tail $out 10]"}
        }
    }
    set package [file join [file dirname $file] package.json]
    if {[file exists $package]} {
        regexp {"version":\s*"([^"]+)"} [run::read $package] - version
    } else {
        regexp {\.version = "([^"]+)"} [run::read [file join $root build.zig.zon]] - version
    }
    set data [run::readBinary $file]
    return [list \
        [list "`ztcl.wasm`" "ztcl $version" [string length $data]] \
        [list "`ztcl.wasm` with `gzip -9`" "ztcl $version" [string length [zlib gzip $data -level 9]]]]
}

proc why::browser-size {} {
    set lines {"| File | Version | Bytes |" "|---|---|---:|"}
    foreach r [browser-size-rows] {
        lassign $r label version size
        lappend lines "| $label | $version | [measure::fmt $size 0] |"
    }
    lappend lines "" "Measured on [clock format [clock seconds] -format %Y-%m-%d]."
    return [join $lines \n]
}

# ---- edge-start

# The path of a runtime from the runtime itself: a shim of a version
# manager is a program that starts the runtime.
proc why::real {name args} {
    set path [string trim [must $name $name {*}$args]]
    if {![file executable $path]} {return [lindex [auto_execok $name] 0]}
    return $path
}

# The rows of the table: a list of the label and the command.
proc why::startRows {} {
    variable ztcl
    variable tmp
    variable wat
    put hi.tcl "puts hi\n"
    put hi.lua "print(\"hi\")\n"
    put hi.py "print(\"hi\")\n"
    put hi.js "console.log(\"hi\")\n"
    put hi.wat $wat
    set version [ztclVersion]
    must "ztcl build" $ztcl build -o built hi.tcl
    set rows [list \
        [list "A program of `ztcl build`, $version" [list [file join $tmp built]]] \
        [list "`ztcl hi.tcl`, $version" [list $ztcl hi.tcl]]]
    set path {console.log(process.execPath)}
    if {[has lua]} {lappend rows [list "Lua [lindex [exec lua -v 2>@1] 1]" {lua hi.lua}]}
    if {[has luajit]} {lappend rows [list [join [lrange [exec luajit -v 2>@1] 0 1]] {luajit hi.lua}]}
    if {[has python3]} {lappend rows [list [string trim [exec python3 --version]] [list [real python3 -c {import sys; print(sys.executable)}] hi.py]]}
    if {[has node]} {lappend rows [list "Node.js [string trim [exec node --version] v\n]" [list [real node -e $path] hi.js]]}
    if {[has deno]} {lappend rows [list "Deno [lindex [exec deno --version] 1]" [list [real deno eval {console.log(Deno.execPath())}] run hi.js]]}
    if {[has bun]} {lappend rows [list "Bun [string trim [exec bun --version]]" [list [real bun -e $path] hi.js]]}
    if {[has qjs]} {
        # The help of QuickJS has the version, and its exit code is 1.
        lassign [run::go qjs --help] - help
        regexp {version (\S+)} $help - v
        lappend rows [list "QuickJS [expr {[info exists v] ? $v : ""}]" {qjs hi.js}]
    }
    if {[has wasmtime]} {lappend rows [list "Wasmtime [lindex [exec wasmtime --version] 1], a module of 1 function" {wasmtime hi.wat}]}
    return $rows
}

proc why::launcher {} {
    variable root
    must "the build of the launcher" zig build-exe -OReleaseSmall -femit-bin=why-launch [file join $root tools bench why-launch.zig]
}

proc why::edge-start {} {
    variable tmp
    variable runs
    variable warm
    launcher
    set load [load]
    set lines {"| Program | First byte, ms | Exit, ms | Peak memory, MiB |" "|---|---:|---:|---:|"}
    foreach r [startRows] {
        lassign $r label cmd
        set first {}
        set last {}
        set rss {}
        foreach line [lrange [split [must $label [file join $tmp why-launch] [expr {$runs + $warm}] {*}$cmd] \n] $warm end] {
            lassign $line a b c
            lappend first $a
            lappend last $b
            lappend rss $c
        }
        lappend lines "| $label | [ms $first] | [ms $last] | [measure::fmt [expr {[measure::median $rss] / 1024.0}] 1] |"
    }
    lappend lines "" [machine $load "Each number is the median of $runs runs."]
    return [join $lines \n]
}

# The median of microseconds, in milliseconds.
proc why::ms {values} {measure::fmt [expr {[measure::median $values] / 1000.0}] 1}

# ---- embed-interp

proc why::embed-interp {} {
    variable root
    set load [load]
    set here [pwd]
    cd $root
    lassign [run::go -err drop zig build interp-cost] code out
    cd $here
    if {$code} {die "zig build interp-cost failed: run it to see the error"}
    set lines {"| Fresh interpreter | Value |" "|---|---:|"}
    foreach {key label unit} {
        init-us "Make it and free it" µs
        eval-us "Make it, run `expr {6 * 7}`, and free it" µs
        heap-kib "The heap that the memory limit counts" KiB
        resident-kib "The resident memory of the process for each live interpreter" KiB
    } {
        if {[regexp -line "^$key (\\S+)\$" $out - v]} {lappend lines "| $label | [measure::fmt $v 1] $unit |"}
    }
    lappend lines "" [machine $load "The times are the medians of 1,000 interpreters, in a ReleaseFast build."]
    return [join $lines \n]
}

# ---- the pages

# The pages of docs/why/ that have the marker lines of a table, each with
# the start and the end of the text between them.
proc why::places {table} {
    variable root
    set out {}
    foreach f [lsort [glob -nocomplain [file join $root docs why *.md]]] {
        set text [encoding convertfrom utf-8 [run::readBinary $f]]
        set head "\n\[//\]: # (numbers $table)\n"
        set at [string first $head $text]
        if {$at < 0} continue
        set at [expr {$at + [string length $head]}]
        set end [string first "\[//\]: # (end numbers)\n" $text $at]
        if {$end < 0} {die "[file tail $f]: no line `\[//\]: # (end numbers)` after the table $table"}
        lappend out [list $f $text $at $end]
    }
    return $out
}

proc why::writeTable {table text} {
    set places [places $table]
    if {![llength $places]} {die "no page of docs/why/ has the table $table"}
    foreach p $places {
        lassign $p f old at end
        set new "[string range $old 0 $at-1]\n$text\n\n[string range $old $end end]"
        set ch [open $f wb]
        puts -nonewline $ch [encoding convertto utf-8 $new]
        close $ch
        puts "wrote $table to docs/why/[file tail $f]"
    }
}

# Compares the sizes of a table on the pages with new builds. Gives the
# count of failures.
proc why::checkTable {table} {
    variable sizes
    if {$table ni $sizes} {
        puts "skip $table: a time or a memory has no check"
        return 0
    }
    set places [places $table]
    if {![llength $places]} {die "no page of docs/why/ has the table $table"}
    set bad 0
    foreach r [$table-rows] {dict set now [lindex $r 0] [lindex $r 2]}
    foreach p $places {
        lassign $p f text at end
        set name docs/why/[file tail $f]
        foreach {- label size} [regexp -all -inline -line {^\| (`[^|]+) \|[^|]*\| ([0-9,]+) \|$} [string range $text $at $end-1]] {
            if {![dict exists $now $label]} {
                puts "skip $name: $label: the tool is not on the PATH"
                continue
            }
            set page [string map {, ""} $size]
            set got [dict get $now $label]
            set off [expr {100.0 * abs($got - $page) / $page}]
            set ok [expr {$off <= 1.0}]
            if {!$ok} {incr bad}
            puts "[expr {$ok ? "ok" : "FAIL"}] $name: $label: the page has $size, the build has [measure::fmt $got 0]"
        }
    }
    return $bad
}

proc why::main {argv} {
    variable tables
    variable ztcl
    variable wasm
    variable runs
    variable tmp
    set write 0
    set check 0
    set names {}
    while {[llength $argv]} {
        set argv [lassign $argv word]
        switch -glob -- $word {
            --ztcl - --wasm - --runs {
                if {![llength $argv]} usage
                set argv [lassign $argv value]
                if {$word eq "--ztcl"} {
                    set ztcl [file normalize $value]
                } elseif {$word eq "--wasm"} {
                    set wasm [file normalize $value]
                } elseif {[string is integer -strict $value] && $value > 0} {
                    set runs $value
                } else usage
            }
            --write {set write 1}
            --check {set check 1}
            default {
                if {$word ni $tables} usage
                lappend names $word
            }
        }
    }
    if {![llength $names] || ($write && $check)} usage
    set tmp [run::tmpdir ztcl-why]
    set bad 0
    foreach table $names {
        if {$check} {
            incr bad [checkTable $table]
        } else {
            set text [$table]
            puts "## $table\n\n$text\n"
            if {$write} {writeTable $table $text}
        }
    }
    finish [expr {$bad ? 1 : 0}]
}

why::main $argv
