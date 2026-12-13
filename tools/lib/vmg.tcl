# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the tools of tools/vm-guest/. Load it with `source`,
# after tools/lib/run.tcl. It runs in ztcl and in tclsh 8.6. It needs the
# capabilities file, channels, exec, and env.

namespace eval vmg {}

# The value of an environment variable, or a default.
proc vmg::env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {return $::env($name)}
    return $default
}

# Runs a program with the output and the error of this script. A failure
# stops the script with the status of the program.
proc vmg::must {args} {
    if {[catch {exec {*}$args >@stdout 2>@stderr} - opts]} {
        exit [run::status $opts]
    }
}

# Prints a message to the standard error and stops with a status.
proc vmg::die {msg {code 1}} {
    puts stderr $msg
    exit $code
}

# The SHA-256 of a file, as 64 hex digits.
proc vmg::sum {file} {
    string range [exec sha256sum $file] 0 63
}

# The SHA-256 of a text.
proc vmg::sumText {text} {
    string range [exec sha256sum << $text] 0 63
}

# Stops the script when a file does not have a SHA-256.
proc vmg::check {sha file} {
    vmg::must sha256sum -c --quiet - << "$sha  $file"
}

# The branch of Alpine in a tools.lock.
proc vmg::branch {lock} {
    foreach line [split [run::read $lock] \n] {
        set w [run::words $line]
        if {[lindex $w 0] eq "branch"} {return [lindex $w 1]}
    }
    return ""
}

# Pads a squashfs file to whole blocks of 4,096 bytes and adds its
# dm-verity hash tree after the data. The proc writes the output of
# veritysetup to LOG, and gives a dict of blocks, data (the size of the
# data in bytes), and hash (the root hash).
proc vmg::verity {img salt log} {
    set size [file size $img]
    set blocks [expr {($size + 4095) / 4096}]
    set data [expr {$blocks * 4096}]
    exec truncate -s $data $img
    if {[catch {exec veritysetup format $img $img --hash-offset=$data --no-superblock \
            --salt=$salt --data-block-size=4096 --hash-block-size=4096 --hash=sha256 > $log 2>@stderr} - opts]} {
        exit [run::status $opts]
    }
    set hash ""
    regexp -line {^Root hash:[[:space:]]*(.*)$} [run::read $log] - hash
    set hash [string trim $hash]
    if {[string length $hash] != 64} {vmg::die "no root hash"}
    return [dict create blocks $blocks data $data hash $hash]
}

# Writes a file.
proc vmg::write {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

# Makes a cpio archive (newc) of the files below ROOT, in the file OUT,
# and gzips it when GZIP is 1 (level 9). Root owns each entry, and the
# top folder has mode 0755. ROOT is often a folder of mktemp -d, with
# mode 0700 and the owner of the build: in a user namespace of the guest,
# root then cannot pass through / (ztcl#1315).
proc vmg::cpio {root out {gzip 0}} {
    set old [pwd]
    file attributes $root -permissions 0755
    cd $root
    if {$gzip} {
        exec find . | cpio -o -H newc -R 0:0 2>/dev/null | gzip -9 > $out
    } else {
        exec find . | cpio -o -H newc -R 0:0 2>/dev/null > $out
    }
    cd $old
}
