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

# A GUID of 32 hex digits from the hex digits of HEX, as the text of the
# command line: version 4 and the variant of RFC 4122, so that the kernel
# and the tools read it as a random GUID.
proc vmg::guid {hex} {
    set h [string tolower [string range $hex 0 31]]
    set h [string replace $h 12 12 4]
    scan [string index $h 16] %x n
    set v [format %x [expr {($n & 0x3) | 0x8}]]
    set h [string replace $h 16 16 $v]
    return "[string range $h 0 7]-[string range $h 8 11]-[string range $h 12 15]-[string range $h 16 19]-[string range $h 20 31]"
}

# The 16 bytes of a GUID on the disk: the first three fields are little
# endian, the last two are bytes in order (UEFI 2.10, appendix A).
proc vmg::guidBytes {guid} {
    lassign [split $guid -] a b c d e
    binary format issH4H12 0x$a 0x$b 0x$c $d $e
}

# A GPT header of 512 bytes for vmg::gpt: MY is its LBA, ALT the LBA of
# the other header, AT the first LBA of its entries.
proc vmg::gptHeader {my alt at first_usable last_usable diskguid ecrc} {
    set h [binary format a8iiiiwwww "EFI PART" 0x10000 92 0 0 $my $alt $first_usable $last_usable]
    append h [vmg::guidBytes $diskguid] [binary format wiii $at 128 128 $ecrc]
    set h [string replace $h 16 19 [binary format i [zlib crc32 $h]]]
    return $h[string repeat \0 [expr {512 - 92}]]
}

# Wraps the image IN in a GPT disk OUT with one partition at LBA 40 (on a
# 4 KiB bound), of type "Linux filesystem data" and with the unique GUID
# PARTUUID and the name NAME (ASCII, at most 36 letters). The layout
# follows UEFI 2.10, section 5.3: a protective MBR in LBA 0, the header
# in LBA 1, 128 entries of 128 bytes in LBAs 2 to 33, and the backup
# entries and header at the end of the disk. The disk GUID is DISKGUID. The same inputs give the same bytes. The size of IN is
# a multiple of 4,096. Returns the offset of the partition in bytes.
proc vmg::gpt {in out name partuuid diskguid} {
    set data [file size $in]
    if {$data % 4096} {vmg::die "gpt: $in is not a multiple of 4096 bytes"}
    set first 40
    set sectors [expr {$data / 512}]
    # The backup: 32 sectors of entries and one of the header, after the
    # partition, with the end of the disk on a 4 KiB bound.
    set total [expr {(($first + $sectors + 33 + 7) / 8) * 8}]
    set last [expr {$total - 1}]
    set entry [vmg::guidBytes 0fc63daf-8483-4772-8e79-3d69d8477de4]
    append entry [vmg::guidBytes $partuuid]
    append entry [binary format www $first [expr {$first + $sectors - 1}] 0]
    # The name in UTF-16LE, 72 bytes with zeros after it.
    foreach ch [split $name ""] {append entry [binary format s [scan $ch %c]]}
    append entry [string repeat \0 [expr {72 - 2 * [string length $name]}]]
    set entries $entry[string repeat \0 [expr {127 * 128}]]
    set ecrc [zlib crc32 $entries]
    set lu [expr {$total - 34}]
    set primary [vmg::gptHeader 1 $last 2 34 $lu $diskguid $ecrc]
    set backup [vmg::gptHeader $last 1 [expr {$total - 33}] 34 $lu $diskguid $ecrc]
    # The protective MBR: one entry of type 0xEE over the disk.
    set mbr [string repeat \0 446]
    append mbr [binary format cc3cc3ii 0 {0 2 0} 0xee {0xff 0xff 0xff} 1 [expr {min($total - 1, 0xffffffff)}]]
    append mbr [string repeat \0 48] \x55\xaa
    set f [open $out w]
    fconfigure $f -translation binary
    puts -nonewline $f $mbr$primary$entries
    puts -nonewline $f [string repeat \0 [expr {($first - 34) * 512}]]
    set i [open $in]
    fconfigure $i -translation binary
    fcopy $i $f
    close $i
    puts -nonewline $f [string repeat \0 [expr {($total - 33 - $first - $sectors) * 512}]]
    puts -nonewline $f $entries$backup
    close $f
    return [expr {$first * 512}]
}
