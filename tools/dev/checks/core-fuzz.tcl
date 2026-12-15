# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The fuzzers and the checks of the protocols and the formats (area core,
# docs/dev/dev-tool.md). A fuzzer runs for a fixed time with the seed of
# the day, so a failure stays the same for one day.

namespace eval dev::check {

# Random procs give the same results in each tier.
check proc-fuzz core {
    set seed [clock format [clock seconds] -format %Y%m%d -gmt 1]
    set out [zig build proc-fuzz -- --seconds 60 --seed $seed --no-tclsh]
    metric seed $seed
    inputs $out
}

# Each command gives the result of its line in tests/api/api-fuzz.tsv,
# and a random call that differs from tclsh is a failure (ztcl#2433).
check api-fuzz core {
    set seed [clock format [clock seconds] -format %Y%m%d -gmt 1]
    set out [sh [shellQuote [runner]] --allow file,channels,exec,clock,event --tclsh tools/fuzz/api-fuzz.tcl -seed $seed]
    metric seed $seed
    if {[regexp {(\d+) fixed calls, (\d+) random calls} $out - f r]} {
        metric fixed $f
        metric random $r
    }
}

# The virtio devices of the VM take random input with no crash.
check virtio-fuzz virtio -needs linux {
    inputs [zig build virtio-fuzz -- --seconds 30]
}

# The DNS parser takes random input with no crash.
check dns-fuzz dns {
    inputs [zig build dns-fuzz -- --seconds 30]
}

# The crypto of TLS passes the Wycheproof vectors.
check tls-wycheproof tls {
    step "fetch the vectors"
    set dir [string trim [sh [shellQuote [info nameofexecutable]] tools/fetch/fetch-wycheproof.tcl]]
    set dir [lindex [split $dir \n] end]
    step "run the vectors"
    vectors [zig build tls-wycheproof -Doptimize=ReleaseSafe -- $dir]
}

# The X.509 checks pass the x509-limbo tests, and the parser takes random
# input with no crash.
check tls-x509 tls {
    step "fetch the limbo"
    set dir [lindex [split [string trim [sh [shellQuote [info nameofexecutable]] tools/fetch/fetch-x509-limbo.tcl]] \n] end]
    step "run the limbo"
    vectors [zig build tls-x509-test -Doptimize=ReleaseSafe -- $dir]
    step "fuzz"
    inputs [zig build x509-fuzz -- --seconds 60]
}

# The TLS client talks to OpenSSL.
check tls-interop tls -needs openssl {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env,event --tclsh tools/test/tls-interop.tcl --quick client
}

# The writers of a boot image: the partition table, the FAT partition,
# the squashfs root, and the verity tree, checked with the tools of Linux.
check image-writers core -needs {linux mksquashfs fsck.fat sfdisk mcopy unsquashfs veritysetup} {
    set d [tmp image]
    set img $d/disk.img
    step "write the image"
    zig build image-sample -- $img
    step "the FAT partition"
    sh fsck.fat -n -v $img.fat
    set table [sh sfdisk --dump $img]
    match "a DOS table" $table "*label: dos*"
    if {[regexp {start= *2048, size= *131072, type=c, bootable} $table]} {
        case "the boot partition" ok
    } else {
        case "the boot partition" fail "no bootable FAT partition at 2048"
    }
    sh cmp $img.fat $img --ignore-initial=0:1048576 --bytes=67108864
    case "the FAT partition is in the image" ok
    file mkdir $d/out
    sh MTOOLS_SKIP_CHECK=1 mcopy -s -n -i $img.fat '::*' $d/out/
    sh diff -r $img.files $d/out
    case "the files of the FAT partition" ok
    step "the squashfs root"
    sh unsquashfs -stat $img.sqfs
    sh unsquashfs -no-progress -d $d/root $img.sqfs
    # diff -r does not compare links: each one becomes a file with its target.
    foreach l [split [string trim [sh "cd $d/root && find . -type l"]] \n] {
        if {$l eq ""} continue
        set target [file readlink $d/root/$l]
        file delete $d/root/$l
        dev::write $d/root/$l.link $target
    }
    sh diff -r $img.sqfs.files $d/root
    case "the files of the root" ok
    foreach {path mode} {bin/ztk 755 app/boot.conf 600 fonts 700} {
        # Tcl 9 reads 0777 and the 00755 of -permissions as decimal, so
        # the mask is 0o777 and the mode comes from file stat.
        file stat $d/root/$path st
        want "the mode of $path" [format %o [expr {$st(mode) & 0o777}]] $mode
    }
    step "the verity tree"
    lassign [dev::read $img.verity.txt] root salt offset blocks
    set verify [list veritysetup verify --no-superblock --hash=sha256 --data-block-size=4096 \
        --hash-block-size=4096 --data-blocks=$blocks --hash-offset=$offset --salt=$salt]
    sh {*}$verify $img.verity $img.verity $root
    case "the verity tree is good" ok
    sh cmp -n $offset $img.sqfs $img.verity
    file copy $img.verity $d/bad.verity
    sh "printf x | dd of=$d/bad.verity bs=1 seek=5000 conv=notrunc 2> /dev/null"
    sh -nofail {*}$verify $d/bad.verity $d/bad.verity $root
    if {$status} {
        case "a changed block fails" ok
    } else {
        case "a changed block fails" fail "veritysetup passed a changed block"
    }
    metric image-size [expr {[file size $img] / 1048576}] MiB
}

}
