# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the fetch tools: the SHA-256 of a file, a download
# with curl, and a tar unpack. Load it with `source`. It runs in ztcl and
# in tclsh 8.6. The capabilities file, channels, and exec are enough.
#
# ztcl has no HTTP client and no tar reader, so `fetch::download` and
# `fetch::untar` start curl and tar.

namespace eval fetch {}

# The SHA-256 of a file, as hex.
proc fetch::sha256 {path} {
    set f [open $path rb]
    set data [read $f]
    close $f
    if {![catch {package require ztcl::crypto}]} {
        return [binary encode hex [ztcl::crypto hash sha256 $data]]
    }
    if {![catch {exec sha256sum $path} out]} {return [lindex $out 0]}
    return [lindex [exec shasum -a 256 $path] 0]
}

# True when PATH is a file with the SHA-256 SUM.
proc fetch::sumok {path sum} {
    expr {[file isfile $path] && [fetch::sha256 $path] eq $sum}
}

# Downloads URL to PATH (a failure raises an error).
proc fetch::download {url path} {
    exec curl -sSfL --retry 3 -o $path $url 2>@stderr
}

# Downloads URL, a tar.gz, and unpacks it into DIR. The flags of tar
# follow DIR.
proc fetch::untar {url dir args} {
    exec curl -fsSL --retry 5 $url | tar -xz --strip-components=1 -C $dir {*}$args 2>@stderr
}

# The folder of the repository: the first folder above the script that
# has build.zig.
proc fetch::root {script} {
    set dir [file dirname [file normalize $script]]
    while {![file exists [file join $dir build.zig]] && [file dirname $dir] ne $dir} {
        set dir [file dirname $dir]
    }
    return $dir
}

# Downloads a Tcl source release into .tcl-src/TAG (the default tag is
# core-8-6-16) and gives the path of the folder.
# The SHA-256 of the archive of GitHub for each tag that the pages of the
# suites run (ztcl#2610). An archive of such a tag with another sum stops
# the fetch before tar reads it. Another tag, such as the newest of a line
# for the nightly counts, has no fixed sum.
namespace eval fetch {
    variable tclSums {
        core-8-6-16 05c061cca79a17efc61ef7c1cd873227a02a7c1fdc114aa6a4ecdd33ecf167f4
        core-9-1-0  78953cd1405d1c845f40cc4f282cf124842f583a8a3b7232c52541bbb78101ad
    }
}

proc fetch::tcl {root {tag core-8-6-16}} {
    variable tclSums
    set dest [file join $root .tcl-src $tag]
    if {![file isdirectory [file join $dest tests]]} {
        set url https://github.com/tcltk/tcl/archive/refs/tags/$tag.tar.gz
        if {![dict exists $tclSums $tag]} {
            file mkdir $dest
            fetch::untar $url $dest
            return $dest
        }
        set tar [file join $root .tcl-src $tag.tar.gz]
        file mkdir [file dirname $tar]
        fetch::download $url $tar
        set want [dict get $tclSums $tag]
        set have [fetch::sha256 $tar]
        if {$have ne $want} {
            file delete $tar
            error "fetch: $tag.tar.gz has the SHA-256 $have, and $want is the one of the tag"
        }
        file mkdir $dest
        # tar reads the file from its standard input: tar of Windows reads
        # the C: of a path as the name of a host.
        exec tar -xz --strip-components=1 -C $dest < $tar 2>@stderr
        file delete $tar
    }
    return $dest
}

# Downloads the benchmark files of kostya/benchmarks (a pinned commit)
# into .kostya/ and gives the path of the folder.
proc fetch::kostya {root} {
    set commit 5bc68b3705fddd0fdb16b8748c4f2c73e1032a43
    set dest [file join $root .kostya]
    set stamp [file join $dest COMMIT]
    set have ""
    if {[file isfile $stamp]} {
        set f [open $stamp]
        set have [string trimright [read $f] \n]
        close $f
    }
    if {$have ne $commit} {
        file delete -force $dest
        file mkdir $dest
        fetch::untar https://github.com/kostya/benchmarks/archive/$commit.tar.gz $dest \
            --wildcards */brainfuck/* */base64/*
        set f [open $stamp w]
        puts $f $commit
        close $f
    }
    return $dest
}
