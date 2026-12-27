# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads the corpus of Tcl C packages of docs/dev/cext.md, checks the
# SHA-256 hash of each archive, and runs corpus-count.tcl on it.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/corpus.tcl [DIR]
#
# The default DIR is ~/.cache/cext-corpus. The SQLite binding is the
# optional tclsqlite3.c of the spike (https://github.com/beetlebugorg/ztcl/tree/011488d898bbaa269ee497cb4c754d24f98a43c0/tools/cext-spike).

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
if {[llength $argv]} {
    set dir [lindex $argv 0]
} else {
    set dir $::env(HOME)/.cache/cext-corpus
}
file mkdir $dir
cd $dir

# Downloads an archive when it is absent, checks its hash, and unpacks it.
proc get {name url sha flag} {
    if {![file exists $name]} {exec curl -sSfL --retry 5 -o $name $url >@stdout 2>@stderr}
    exec sha256sum -c --quiet - << "$sha  $name" >@stdout 2>@stderr
    exec tar $flag $name >@stdout 2>@stderr
}
get tcl.tgz https://prdownloads.sourceforge.net/tcl/tcl8.6.16-src.tar.gz 91cb8fa61771c63c262efb553059b7c7ad6757afa5857af6265e4b0bdc2a14a5 -xzf
get tcltls.tgz https://core.tcl-lang.org/tcltls/uv/tcltls-1.7.22.tar.gz e84e2b7a275ec82c4aaa9d1b1f9786dbe4358c815e917539ffe7f667ff4bc3b4 -xzf
get memchan.tgz https://sourceforge.net/projects/memchan/files/memchan/2.3/Memchan2.3.tar.gz/download adaa5952fe532a917372dcdbc873c082656c49b613d92b09e7938d8f276f2749 -xzf
get tclx.tbz https://sourceforge.net/projects/tclx/files/TclX/8.4.1/tclx8.4.1.tar.bz2/download a9b41f606ec6c1268b9c78512e6e1cb533bd9ae3e786e650d111fc16ffe758ec -xjf
file mkdir sqlite
if {[info exists ::env(SPIKE)]} {set spike $::env(SPIKE)} else {set spike $::env(HOME)/.cache/cext-spike}
if {[file exists $spike/bld/tclsqlite3.c]} {
    file copy -force $spike/bld/tclsqlite3.c $spike/bld/sqlite3.h sqlite
}
set p tcl8.6.16/pkgs
exec [info nameofexecutable] --allow file,channels,exec --tclsh $here/corpus-count.tcl tcl8.6.16 sqlite $p/itcl4.3.2 $p/tdbc1.1.10 $p/tdbcmysql1.1.10 \
    $p/tdbcodbc1.1.10 $p/tdbcpostgres1.1.10 $p/thread2.8.11 tcltls-1.7.22 Memchan2.3 tclx8.4 > counts.tsv 2>@stderr
puts "$dir/counts.tsv"
