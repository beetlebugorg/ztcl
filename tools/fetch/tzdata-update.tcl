# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the zone data of the build (src/tzdata/zones.bin and
# src/tzdata/VERSION) from a signed release of tzdata:
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/fetch/tzdata-update.tcl VERSION
#
# VERSION is a year and a letter, for example 2026f. The script fetches
# tzcode and tzdata of VERSION and their signatures from IANA, checks
# each signature with the key of the tz project, builds zic with the C
# compiler of Zig, runs `zic -b slim` on the data files of a standard
# install, and packs the result with tools/gen/tzpack.zig. It needs curl,
# gpg, tar, and zig, on Linux or macOS. The data of tzdata and the files
# of zic are in the public domain.

proc die {msg {code 1}} {
    puts stderr "tzdata-update: $msg"
    exit $code
}

if {$argc != 1} {
    puts stderr "usage: tools/fetch/tzdata-update.tcl VERSION"
    exit 2
}
set v [lindex $argv 0]
if {![regexp {^[0-9]{4}[a-z]$} $v]} {
    die "a version is a year and a letter, such as 2026f" 2
}
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
# The key of the tz project (Paul Eggert), by its full fingerprint.
set key 7E3792A9D8ACF7D633BC1588ED97E90E62AA7E34
set work [file normalize [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] tzdata-update.[pid]]]
file mkdir $work
proc cleanup {} {file delete -force $::work}
set rc [catch {
    cd $work
    set base https://data.iana.org/time-zones/releases
    foreach f [list tzcode$v.tar.gz tzdata$v.tar.gz] {
        foreach u [list $f $f.asc] {
            exec curl -sSfL --retry 3 -o $u $base/$u 2>@stderr
        }
    }
    set ::env(GNUPGHOME) $work/gnupg
    file mkdir $work/gnupg
    file attributes $work/gnupg -permissions 0700
    exec curl -sSfL --retry 3 -o key.asc https://keys.openpgp.org/vks/v1/by-fingerprint/$key 2>@stderr
    exec gpg --batch --quiet --import key.asc 2>@stderr
    foreach f [list tzcode$v.tar.gz tzdata$v.tar.gz] {
        # VALIDSIG names the fingerprint of the key of a good signature.
        catch {exec gpg --batch --status-fd 1 --verify $f.asc $f 2>/dev/null} status
        if {![string match "*VALIDSIG $key*" $status]} {
            error "$f has no good signature of the key $key"
        }
    }
    file mkdir src
    foreach f [list tzcode$v.tar.gz tzdata$v.tar.gz] {exec tar -xzf $f -C src}
    # The two headers that the Makefile of tzcode writes.
    set h [open src/version.h w]
    puts $h "static char const PKGVERSION\[\]=\"(tzcode) \";\nstatic char const TZVERSION\[\]=\"$v\";\nstatic char const REPORT_BUGS_TO\[\]=\"tz@iana.org\";"
    close $h
    set h [open src/tzdir.h w]
    puts $h "#ifndef TZDEFAULT\n# define TZDEFAULT \"/etc/localtime\"\n#endif\n#ifndef TZDIR\n# define TZDIR \"/usr/share/zoneinfo\"\n#endif"
    close $h
    exec zig cc -O2 -o src/zic src/zic.c -DHAVE_GETTEXT=0 2>@stderr
    # The data files of `make install`: TDATA of the Makefile of tzcode.
    cd src
    exec $work/src/zic -b slim -d $work/out africa antarctica asia australasia europe northamerica southamerica etcetera factory backward 2>@stderr
    cd $root
    exec zig build tzpack -- $work/out $v src/tzdata/zones.bin >@stdout 2>@stderr
    set h [open src/tzdata/VERSION w]
    puts $h $v
    close $h
} err]
cd $root
cleanup
if {$rc} {die $err}
puts "tzdata-update: src/tzdata/zones.bin is tzdata $v"
