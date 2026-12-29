# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Collects the source of each package of the tools disk, for the release
# page of a guest image (docs/dev/vm-image-sources.md):
#
#   tclsh tools/vm-guest/tools-sources.tcl OUT
#   tclsh tools/vm-guest/tools-sources.tcl --licenses DIR OUT
#
# It runs in tclsh 8.6 and in ztcl (with --allow file,channels,exec). It
# needs curl, tar, and openssl.
#
# For each origin and aports commit of tools.lock, it reads the APKBUILD of
# main/ORIGIN at that commit of aports, reads its sha512sums block (the
# name and the SHA-512 of each source file), and downloads each file: from
# the distfiles mirror of the branch of Alpine for an upstream file, or
# from aports at that commit for a file of the package folder. Each file
# must match its SHA-512. OUT gets one folder ORIGIN-COMMIT for each, and
# SOURCES.txt with the list. The script runs no code of an APKBUILD: it
# only reads the block of hashes.
#
# The packages of Alpine have no license files, so with --licenses the
# script also copies the license files of each upstream archive (COPYING,
# LICENSE, COPYRIGHT, NOTICE, and their forms, at most two folders deep)
# into DIR/ORIGIN/, and the pinned text of LICENSE_TEXTS for an origin with
# none. tools-disk.tcl puts DIR on the tools disk in /usr/share/licenses.

set here [file dirname [file normalize [info script]]]
# aports: the mirror of Alpine on GitHub first, then its GitLab, which
# refuses some automated downloads (HTTP 418 on the runners of CI). Each
# file is checked by its hash, so the mirror needs no trust.
set APORTS {https://raw.githubusercontent.com/alpinelinux/aports https://gitlab.alpinelinux.org/alpine/aports/-/raw}
set DISTFILES https://distfiles.alpinelinux.org/distfiles
set LICENSE_NAME {^(copying|license|licence|copyright|notice|unlicense)([._-].*)?$}
set ARCHIVE {\.(tar\.(gz|xz|bz2)|tgz)$}
# The license text of an origin whose source has no license file:
# {file url sha256}.
set LICENSE_TEXTS {
    ca-certificates {{MPL-2.0.txt https://www.mozilla.org/media/MPL/2.0/index.txt 3f3d9e0024b1921b067d6f7f88deb4a60cbe7a78e76c64e3f1d7fc3b779b9d04}}
}
set work [file join [pwd] .tools-sources-[pid]]
file mkdir $work

proc die {msg} {
    puts stderr $msg
    file delete -force $::work
    exit 1
}

proc readbin {path} {
    set f [open $path rb]
    set d [read $f]
    close $f
    return $d
}

proc writebin {path data} {
    set f [open $path wb]
    puts -nonewline $f $data
    close $f
}

# The bytes at URL, or an error with the address and the reason. curl itself
# tries again after a busy server. A broken connection gets a new try here, and
# an answer such as 404 (the status 22 of curl) gets none, as `aports` then
# asks the next server.
proc get {url} {
    set p [file join $::work download]
    foreach pause {2000 5000 10000 0} {
        file delete $p
        if {![catch {exec curl -sSfL --retry 3 --max-time 300 -A ztcl-tools-sources -o $p $url 2>@1} why opts]} {return [readbin $p]}
        set why "$url: [lindex [split $why \n] 0]"
        if {!$pause || [lindex [dict get $opts -errorcode] 2] == 22} break
        puts stderr "tools-sources: $why: again in [expr {$pause / 1000}] s"
        after $pause
    }
    error $why
}

proc digest {alg data} {
    set p [file join $::work digest]
    writebin $p $data
    return [lindex [exec openssl dgst -$alg -r $p] 0]
}

# A file of aports at a commit: {data url}.
proc aports {commit path} {
    global APORTS
    set last ""
    foreach base $APORTS {
        set url $base/$commit/$path
        if {![catch {get $url} data]} {return [list $data $url]}
        set last $data
    }
    error $last
}

# The license files of the archives of FOLDER, into OUT/ORIGIN.
proc licenses {origin folder out} {
    global ARCHIVE LICENSE_NAME LICENSE_TEXTS work
    set dest [file join $out $origin]
    set n 0
    foreach path [lsort [glob -nocomplain -directory $folder *]] {
        if {![regexp $ARCHIVE [file tail $path]]} continue
        set tmp [file join $work untar]
        file delete -force $tmp
        file mkdir $tmp
        exec tar -xf $path -C $tmp --no-same-owner 2>/dev/null
        # The members of at most 3 path parts: the top folder, one more
        # folder, and the file.
        foreach p [walk $tmp 2] {
            set rel [string range $p [string length $tmp]+1 end]
            set parts [file split $rel]
            if {[file type $p] ne "file" || [llength $parts] > 3} continue
            if {![regexp -nocase $LICENSE_NAME [lindex $parts end]]} continue
            set target [file join $dest {*}[lrange $parts 1 end]]
            file mkdir [file dirname $target]
            file copy -force $p $target
            incr n
        }
        file delete -force $tmp
    }
    if {[dict exists $LICENSE_TEXTS $origin]} {
        foreach t [dict get $LICENSE_TEXTS $origin] {
            lassign $t fname url want
            set data [get $url]
            if {[digest sha256 $data] ne $want} {die "$origin: $fname does not match its SHA-256"}
            file mkdir $dest
            writebin [file join $dest $fname] $data
            incr n
        }
    }
    if {$n == 0} {die "$origin: no license file in its source"}
}

# The paths under DIR down to DEPTH folders (a path of a folder comes too).
proc walk {dir depth} {
    set out {}
    foreach p [glob -nocomplain -directory $dir -types {f d l} *] {
        lappend out $p
        if {$depth > 0 && [file type $p] eq "directory"} {lappend out {*}[walk $p [expr {$depth - 1}]]}
    }
    return $out
}

proc main {out lic} {
    global here DISTFILES
    set branch ""
    set pairs {}
    set f [open [file join $here tools.lock]]
    set lines [split [read $f] \n]
    close $f
    foreach line $lines {
        set w [string trim $line]
        if {$w eq "" || [string index $w 0] eq "#"} continue
        set fl [regexp -all -inline {\S+} $w]
        if {[lindex $fl 0] eq "branch"} {
            set branch [lindex $fl 1]
        } elseif {[lindex $fl 0] in {pkg root}} {
            set pair [list [lindex $fl 5] [lindex $fl 6]]
            if {$pair ni $pairs} {lappend pairs $pair}
        }
    }
    file mkdir $out
    set listing [list "# The sources of the tools disk: Alpine $branch, aports at the commit of each package." ""]
    foreach pair [lsort -ascii -index 0 [lsort -ascii -index 1 $pairs]] {
        lassign $pair origin commit
        if {![regexp {^[a-z0-9+._-]+$} $origin] || ![regexp {^[0-9a-f]{40}$} $commit]} {
            die "bad origin or commit: $origin $commit"
        }
        set folder [file join $out $origin-[string range $commit 0 11]]
        file mkdir $folder
        lassign [aports $commit main/$origin/APKBUILD] apkbuild apkbuild_url
        writebin [file join $folder APKBUILD] $apkbuild
        if {![regexp {(?w)^sha512sums="([^"]*)"} [encoding convertfrom utf-8 $apkbuild] - block]} {
            die "$origin: no sha512sums in APKBUILD"
        }
        lappend listing "$origin $commit $apkbuild_url"
        foreach entry [split [string trim $block] \n] {
            lassign $entry want name
            if {[string first / $name] >= 0 || [string index $name 0] eq "."} {
                die "$origin: bad file name $name"
            }
            if {[catch {get $DISTFILES/$branch/$name} data]} {
                lassign [aports $commit main/$origin/$name] data where
            } else {
                set where $DISTFILES/$branch/$name
            }
            if {[digest sha512 $data] ne $want} {die "$origin: $name does not match its SHA-512"}
            writebin [file join $folder $name] $data
            lappend listing "  $name sha512:$want $where"
        }
        if {$lic ne ""} {licenses $origin $folder $lic}
    }
    set f [open [file join $out SOURCES.txt] w]
    puts -nonewline $f "[join $listing \n]\n"
    close $f
}

set args $argv
set lic ""
if {[llength $args] == 3 && [lindex $args 0] eq "--licenses"} {
    set lic [lindex $args 1]
    set args [lrange $args 2 end]
}
if {[llength $args] != 1} {
    puts stderr "usage: tools-sources.tcl ?--licenses DIR? OUT"
    exit 1
}
main [lindex $args 0] $lic
file delete -force $work
