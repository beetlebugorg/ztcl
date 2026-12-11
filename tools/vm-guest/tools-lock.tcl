# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes tools.lock, the pinned packages of the tools disk of the guest
# image (docs/dev/vm-image.md): Alpine packages of the musl C library, bash,
# git, jq, and the root certificates, with their dependencies, for arm64
# and x86_64, and the packages of the root disk: BusyBox and the time zone
# data.
#
#   tclsh tools/vm-guest/tools-lock.tcl > tools/vm-guest/tools.lock
#
# It runs in tclsh 8.6 and in ztcl (with --allow file,channels,exec). It
# needs curl, openssl, and the network. For each architecture it checks
# the chain of Alpine:
#
# 1. The signature of APKINDEX.tar.gz with the key of alpine-keys/ that
#    it names (RSA with SHA-1 over the gzip streams after the first), and
#    the SHA-256 of that key file against KEYS below.
# 2. For each package, the SHA-1 of its control stream against the field
#    C: of the index.
# 3. The SHA-256 of its data stream against `datahash` of its .PKGINFO.
#
# The lock then has the SHA-256 of each package file, and tools-disk.tcl
# checks only that. The packages have no license files: tools-sources.tcl
# takes them from the source of each package.

set here [file dirname [file normalize [info script]]]
source $here/../lib/inflate.tcl

set BRANCH v3.24
set MIRROR https://dl-cdn.alpinelinux.org/alpine
set WANT {musl bash git jq ca-certificates-bundle}
# The packages of the root disk: BusyBox, static with musl, and the time
# zone data of /usr/share/zoneinfo.
set ROOT {busybox-static tzdata}
set ARCHS {arm64 aarch64 x86_64 x86_64}
# The keys of alpine-keys in aports (main/alpine-keys), by file name.
set KEYS {
    alpine-devel@lists.alpinelinux.org-616ae350.rsa.pub d11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d
    alpine-devel@lists.alpinelinux.org-6165ee59.rsa.pub 207e4696d3c05f7cb05966aee557307151f1f00217af4143c1bcaf33b8df733f
}
set work [file join [pwd] .tools-lock-[pid]]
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

# The bytes at URL.
proc get {url} {
    set p [file join $::work download]
    if {[catch {exec curl -sSfL --retry 3 --max-time 300 -o $p $url 2>@stderr} err]} {
        die "$url: $err"
    }
    return [readbin $p]
}

# The hex digest ALG of the bytes DATA, from openssl.
proc digest {alg data} {
    set p [file join $::work digest]
    writebin $p $data
    set out [exec openssl dgst -$alg -r $p]
    return [lindex $out 0]
}

# The first n gzip streams of DATA as raw compressed bytes, with the rest
# as the last. A prefix of the data goes through the inflate first, since
# the streams that matter are small and the last one can be large.
proc streams {data n} {
    set size 16384
    while 1 {
        set prefix [string range $data 0 $size-1]
        set B [inflate::bytes $prefix]
        set pos 0
        set out {}
        if {![catch {
            for {set i 0} {$i < $n - 1} {incr i} {
                lassign [inflate::gzip $B $pos] - end
                lappend out [string range $data $pos $end-1]
                set pos $end
            }
        }]} {
            lappend out [string range $data $pos end]
            return $out
        }
        if {$size >= [string length $data]} {die "a gzip stream is not valid"}
        set size [expr {$size * 4}]
    }
}

# The members of a tar archive in DATA as {name content} pairs. A pax
# header (x) or a GNU long name (L) gives the name of the next member.
proc untar {data} {
    set out {}
    set pos 0
    set n [string length $data]
    set override ""
    while {$pos + 512 <= $n} {
        set hdr [string range $data $pos [expr {$pos + 511}]]
        if {[string trim $hdr "\0"] eq ""} {incr pos 512; continue}
        set name [lindex [split [string range $hdr 0 99] "\0"] 0]
        set size [scan [string trim [lindex [split [string range $hdr 124 135] "\0"] 0]] %o]
        set type [string index $hdr 156]
        set prefix [lindex [split [string range $hdr 345 499] "\0"] 0]
        if {[string range $hdr 257 261] eq "ustar" && $prefix ne ""} {set name $prefix/$name}
        incr pos 512
        set body [string range $data $pos [expr {$pos + $size - 1}]]
        incr pos [expr {($size + 511) / 512 * 512}]
        if {$type eq "x"} {
            foreach rec [split $body \n] {
                if {[regexp {^\d+ path=(.*)$} $rec - v]} {set override [encoding convertfrom utf-8 $v]}
            }
            continue
        }
        if {$type eq "L"} {
            set override [lindex [split $body "\0"] 0]
            continue
        }
        if {$type eq "g"} continue
        if {$override ne ""} {set name $override; set override ""}
        lappend out [list $name $body]
    }
    return $out
}

proc untargz {gz} {
    untar [inflate::gunzip $gz]
}

proc member {members name} {
    foreach m $members {if {[lindex $m 0] eq $name} {return [lindex $m 1]}}
    die "no member $name"
}

proc check_sig {sigstream signed what} {
    global KEYS here work
    set members [untargz $sigstream]
    set m [lindex $members 0]
    set name [string map {.SIGN.RSA. {}} [lindex $m 0]]
    if {![dict exists $KEYS $name]} {die "$what: signed with an unknown key $name"}
    set key [file join $here alpine-keys $name]
    if {[digest sha256 [readbin $key]] ne [dict get $KEYS $name]} {die "$what: the key file $name changed"}
    writebin $work/sig [lindex $m 1]
    writebin $work/data $signed
    if {[catch {exec openssl dgst -sha1 -verify $key -signature $work/sig $work/data}]} {
        die "$what: bad signature"
    }
}

# {pkgs provides}: dicts of the index of one architecture.
proc index {arch} {
    global MIRROR BRANCH
    set raw [get $MIRROR/$BRANCH/main/$arch/APKINDEX.tar.gz]
    lassign [streams $raw 2] sig signed
    check_sig $sig $signed "APKINDEX $arch"
    set text [encoding convertfrom utf-8 [member [untargz $signed] APKINDEX]]
    set pkgs {}
    set provides {}
    foreach block [split [string map [list "\n\n" "\x01"] [string trim $text]] "\x01"] {
        set d {}
        foreach line [split $block \n] {
            set i [string first : $line]
            if {$i < 0} {dict set d $line ""} else {dict set d [string range $line 0 $i-1] [string range $line $i+1 end]}
        }
        set p [dict get $d P]
        dict set pkgs $p $d
        if {![dict exists $provides $p]} {dict set provides $p $p}
        if {[dict exists $d p]} {
            foreach x [dict get $d p] {
                set k [lindex [split $x =] 0]
                if {![dict exists $provides $k]} {dict set provides $k $p}
            }
        }
    }
    return [list $pkgs $provides]
}

proc visit {pkgs provides n} {
    global seen order
    if {[string index $n 0] eq "!"} return
    foreach op {< > = ~} {set n [lindex [split $n $op] 0]}
    if {![dict exists $provides $n]} return
    set n [dict get $provides $n]
    if {[dict exists $seen $n]} return
    dict set seen $n 1
    set deps {}
    if {[dict exists $pkgs $n D]} {set deps [dict get $pkgs $n D]}
    foreach dep $deps {visit $pkgs $provides $dep}
    lappend order $n
}

proc resolve {pkgs provides want} {
    global seen order
    set seen {}
    set order {}
    foreach w $want {visit $pkgs $provides $w}
    return $order
}

# Downloads a package, checks it, and gives {aports-commit sha256}.
proc fetchpkg {arch d} {
    global MIRROR BRANCH
    set name "[dict get $d P]-[dict get $d V].apk"
    set data [get $MIRROR/$BRANCH/main/$arch/$name]
    lassign [streams $data 3] - control payload
    set c "Q1[binary encode base64 [binary decode hex [digest sha1 $control]]]"
    if {$c ne [dict get $d C]} {die "$name: the control stream does not match the index"}
    set info [encoding convertfrom utf-8 [member [untargz $control] .PKGINFO]]
    set want {}
    set commit {}
    foreach l [split $info \n] {
        if {[string match "datahash = *" $l]} {lappend want [string range $l 11 end]}
        if {[string match "commit = *" $l]} {lappend commit [string range $l 9 end]}
    }
    if {$want ne [list [digest sha256 $payload]]} {die "$name: the data stream does not match its datahash"}
    if {[llength $commit] != 1} {die "$name: no aports commit in .PKGINFO"}
    return [list [lindex $commit 0] [digest sha256 $data]]
}

proc emit {kind arch a pkgs provides want} {
    foreach n [resolve $pkgs $provides $want] {
        set d [dict get $pkgs $n]
        lassign [fetchpkg $a $d] commit sha
        set lic [string map {{ } _} [expr {[dict exists $d L] ? [dict get $d L] : ""}]]
        puts "$kind $arch $n [dict get $d V] $lic [dict get $d o] $commit $sha"
    }
}

puts "# The packages of the tools disk (tools/vm-guest/tools-lock.tcl made it)."
puts "# pkg ARCH NAME VERSION LICENSE ORIGIN APORTS-COMMIT SHA256, and root for"
puts "# a package of the root disk."
puts "branch $BRANCH"
foreach {arch a} $ARCHS {
    lassign [index $a] pkgs provides
    emit root $arch $a $pkgs $provides $ROOT
    emit pkg $arch $a $pkgs $provides $WANT
}
file delete -force $work
