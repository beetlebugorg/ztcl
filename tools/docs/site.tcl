# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds the docs site with Flight Manual (beetlebugorg/flight-manual).
# The list of pages, the page template, and the plugin of the site are in
# docs/site/fm/ of this repository. The tool:
#
# 1. gets Flight Manual at the commit of `pin` below into
#    zig-out/flight-manual, or uses the checkout of -fm DIR;
# 2. writes the JSON files of the command reference (zig-out/fm/) with
#    tools/refdoc.tcl, and the examples of the reference in C, Zig, Go,
#    and Rust (zig-out/fm/ports/) with tools/docs/ports.tcl, for the
#    plugin of the site;
# 3. builds the site into OUT with the `ztcl` program of zig-out/bin, or
#    the program of -runner FILE;
# 4. sets the pages of the menu as one book, OUT/ztcl.pdf, with
#    tools/docs/site-pdf.tcl.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/site.tcl ?-fm DIR? ?-runner FILE? OUT
#
# The model of the search by meaning trains in the runner. A Debug runner
# takes more than 30 min for it, so CI gives a ReleaseSafe runner with
# -runner.
#
# Build the `ztcl` program and the playground first:
# `zig build install wasm wasm-threads wasm-shell wasm-host`.

# The commit of Flight Manual that builds the site. A change of the site
# in Flight Manual goes in with a change of this pin.
set pin 1edf7997cd703e4adf8a01b69876f876e708d3b4
set repo https://github.com/beetlebugorg/flight-manual

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set fm ""
set out ""
set runner ""
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    if {$a eq "-fm"} {
        set fm [file normalize [lindex $argv [incr i]]]
    } elseif {$a eq "-runner"} {
        set runner [file normalize [lindex $argv [incr i]]]
    } elseif {$out eq "" && ![string match -* $a]} {
        set out [file normalize $a]
    } else {
        puts stderr "usage: site.tcl ?-fm DIR? ?-runner FILE? OUT"
        exit 2
    }
}
if {$out eq ""} {
    puts stderr "usage: site.tcl ?-fm DIR? ?-runner FILE? OUT"
    exit 2
}

# The `ztcl` program of zig-out/bin. On Windows only ztcl.exe runs.
foreach name {ztcl.exe ztcl} {
    if {$runner ne ""} break
    set path [file join $root zig-out bin $name]
    if {[file isfile $path]} { set runner $path; break }
}
if {$runner eq ""} {
    puts stderr "site: zig-out/bin/ztcl is missing: run `zig build` first"
    exit 1
}


proc fail {message} {
    puts stderr "site: $message"
    exit 1
}

# Runs a program and gives its output. An error ends the tool.
proc run {args} {
    if {[catch {exec {*}$args 2>@1} text]} {
        fail "[lindex $args 0] failed:\n$text"
    }
    return $text
}

# Flight Manual at the commit of the pin, with git.
if {$fm eq ""} {
    set fm [file join $root zig-out flight-manual]
    set have ""
    if {[file isdirectory [file join $fm .git]]} {
        catch {exec git -C $fm rev-parse HEAD 2>@1} have
    }
    if {$have ne $pin} {
        file delete -force $fm
        file mkdir $fm
        run git -C $fm init -q
        run git -C $fm fetch -q --depth 1 $repo $pin
        run git -C $fm checkout -q FETCH_HEAD
    }
}
# The site file, the list of pages, the style, and the plugin of the
# site are in docs/site/fm/ of this repository: Flight Manual knows no
# project.
set sitefile [file join $root docs site fm site.fm]

# The JSON files of the command reference.
file mkdir [file join $root zig-out fm]
foreach kind {pages legacy} {
    run $runner --allow interp,file,channels,exec --tclsh [file join $root tools refdoc.tcl] \
        $kind [file join $root zig-out fm $kind.json]
}
# The time of each entry of changes/: the name, a tab, and the ISO 8601
# UTC time of the commit that added the file. A file that git does not
# know has the time of now.
set tsv {}
foreach f [lsort [glob -nocomplain -tails -directory [file join $root changes] *.md]] {
    if {$f eq "README.md"} { continue }
    set t ""
    catch {
        set t [string trim [exec env TZ=UTC git -C $root log --diff-filter=A -1 \
            --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd -- changes/$f]]
    }
    if {$t eq ""} { set t [string trim [exec date -u +%Y-%m-%dT%H:%M:%SZ]] }
    append tsv $f \t $t \n
}
set ch [open [file join $root zig-out fm changes.tsv] w]
puts -nonewline $ch $tsv
close $ch

# The examples of the reference in C, Zig, Go, and Rust (ztcl#2045).
run $runner --allow interp,file,channels,exec --tclsh [file join $root tools docs ports.tcl] \
    [file join $root zig-out fm ports]

# The site. The plugin of the site gets the capability file of its site
# file, so Flight Manual needs no exec.
puts [run $runner --allow interp,file,channels --tclsh [file join $fm main.tcl] \
    build -site $sitefile -root $root $out]

# The book: the Markdown files of pdf-pages.txt, which the plugin writes.
set list [file join $out pdf-pages.txt]
if {![file exists $list]} { fail "the build wrote no pdf-pages.txt" }
set text [run $runner --allow file,channels --tclsh [file join $root tools docs site-pdf.tcl] \
    $root $list [file join $out ztcl.pdf]]
file delete $list
puts "ztcl.pdf: [lindex [split $text \n] 0]"
