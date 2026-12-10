# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Counts the stubs slots that each package of a corpus of Tcl C packages
# names. Each C file goes through the C preprocessor with USE_TCL_STUBS,
# so each call of the Tcl C API becomes tclStubsPtr->field (or one of the
# other three tables). The scan reads only that preprocessor output.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/cext/corpus-count.tcl TCL_SRC PKG_DIR... > counts.tsv
#
# Output: table, field, the count of packages that name it, the packages.

set tcl [lindex $argv 0]
set pkgs [lrange $argv 1 end]
set pat {\y(tclStubsPtr|tclIntStubsPtr|tclPlatStubsPtr|tclIntPlatStubsPtr)\s*->\s*(\w+)}
set tab {tclStubsPtr pub tclIntStubsPtr int tclPlatStubsPtr plat tclIntPlatStubsPtr intplat}
set skip {win macosx mac tests compat}

# Collects the .c files and the folders with a .h file under DIR.
proc walk {dir} {
    global skip
    set files [glob -nocomplain -directory $dir -types f *]
    set res [list {} {}]
    set inc {}
    set cs {}
    foreach f $files {
        if {[string match *.h $f]} {set inc [list $dir]}
        if {[string match *.c $f]} {lappend cs $f}
    }
    foreach d [glob -nocomplain -directory $dir -types d *] {
        if {[file tail $d] in $skip} continue
        lassign [walk $d] i c
        lappend inc {*}$i
        lappend cs {*}$c
    }
    return [list $inc $cs]
}

set use {}
foreach p $pkgs {
    set name [file tail [string trimright $p /]]
    lassign [walk $p] inc files
    set inc [lsort -unique $inc]
    set seen {}
    set ok 0
    set iflags {}
    foreach d $inc {lappend iflags -I$d}
    foreach f [lsort $files] {
        if {[catch {exec cc -E -P -w -DUSE_TCL_STUBS -DHAVE_UNISTD_H -DHAVE_STDINT_H \
                -DHAVE_LIMITS_H -DHAVE_STDLIB_H -DHAVE_STRING_H -DPACKAGE_NAME="x" -DPACKAGE_VERSION="1" \
                -DVERSION="1" -I$tcl/generic -I$tcl/unix {*}$iflags $f 2>/dev/null} out]} continue
        incr ok
        foreach {- t fld} [regexp -all -inline $pat $out] {
            dict set seen [dict get $tab $t] $fld 1
        }
    }
    set n 0
    dict for {t flds} $seen {
        dict for {fld -} $flds {
            incr n
            dict lappend use [list $t $fld] $name
        }
    }
    puts stderr "$name: $ok of [llength $files] files, $n slots"
}
set rows {}
dict for {k ps} $use {lappend rows [list {*}$k $ps]}
set rows [lsort -index 1 [lsort -index 0 $rows]]
set rows [lsort -integer -decreasing -command {apply {{a b} {expr {[llength [lindex $a 2]] - [llength [lindex $b 2]]}}}} $rows]
foreach r $rows {
    lassign $r t fld ps
    puts "$t\t$fld\t[llength $ps]\t[join [lsort $ps] ,]"
}
