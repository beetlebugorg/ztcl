# Tests of the Tcl release switch (-tcl 8.6, 9.0, and 9.1), moved from
# src/tcl9_tests.zig (ztcl#1682). Each script has a case for each
# release: NAME 8.6 has the result of tclsh 8.6.16, and NAME 9.1 has
# the result of tclsh 9.1.0. NAME 9.0 follows 9.1, with the version
# values of Tcl 9.0.4 (ztcl#1359).

test {the release sets the version and the patch level/1 8.6} {info tclversion} 8.6 -tcl 8.6
test {the release sets the version and the patch level/1 9.1} {info tclversion} 9.1 -tcl 9.1
test {the release sets the version and the patch level/2 8.6} {info patchlevel} 8.6.16 -tcl 8.6
test {the release sets the version and the patch level/2 9.1} {info patchlevel} 9.1.0 -tcl 9.1
test {the release sets the version and the patch level/3 8.6} {list $tcl_version $tcl_patchLevel} {8.6 8.6.16} -tcl 8.6
test {the release sets the version and the patch level/3 9.1} {list $tcl_version $tcl_patchLevel} {9.1 9.1.0} -tcl 9.1
test {the release sets the version and the patch level/4 8.6} {package provide Tcl} 8.6.16 -tcl 8.6 -allow package
test {the release sets the version and the patch level/4 9.1} {package provide Tcl} 9.1.0 -tcl 9.1 -allow package
test {the release sets the version and the patch level/5 8.6} {package require Tcl} 8.6.16 -tcl 8.6 -allow package
test {the release sets the version and the patch level/5 9.1} {package require Tcl} 9.1.0 -tcl 9.1 -allow package
test {the release sets the version and the patch level/6 8.6} {package vsatisfies [package provide Tcl] 9} 0 -tcl 8.6 -allow package
test {the release sets the version and the patch level/6 9.1} {package vsatisfies [package provide Tcl] 9} 1 -tcl 9.1 -allow package

test {a child interpreter follows the release of its parent/1 8.6} {interp create c; c eval info patchlevel} 8.6.16 -tcl 8.6 -allow interp
test {a child interpreter follows the release of its parent/1 9.1} {interp create c; c eval info patchlevel} 9.1.0 -tcl 9.1 -allow interp
test {a child interpreter follows the release of its parent/2 8.6} {interp create c -tcl 9.1; c eval info patchlevel} 9.1.0 -tcl 8.6 -allow interp -ztcl {interp create -tcl is an option of ztcl}
test {a child interpreter follows the release of its parent/2 9.1} {interp create c -tcl 9.1; c eval info patchlevel} 9.1.0 -tcl 9.1 -allow interp
test {a child interpreter follows the release of its parent/3 8.6} {interp create -tcl 8.6 c; c eval info patchlevel} 8.6.16 -tcl 8.6 -allow interp -ztcl {interp create -tcl is an option of ztcl}
test {a child interpreter follows the release of its parent/3 9.1} {interp create -tcl 8.6 c; c eval info patchlevel} 8.6.16 -tcl 9.1 -allow interp
test {the release 9.0 sets the version and the patch level/1 9.0} {list [info tclversion] [info patchlevel] $tcl_version $tcl_patchLevel} {9.0 9.0.4 9.0 9.0.4} -tcl 9.0
test {the release 9.0 sets the version and the patch level/2 9.0} {package provide Tcl} 9.0.4 -tcl 9.0 -allow package
test {a child interpreter follows the release of its parent/8 9.0} {interp create c; c eval info patchlevel} 9.0.4 -tcl 9.0 -allow interp
test {a child interpreter follows the release of its parent/9 9.1} {interp create c -tcl 9.0; list [c eval info tclversion] [c eval info patchlevel]} {9.0 9.0.4} -tcl 9.1 -allow interp
test {the release 9.0 follows the commands of 9.1/1 9.0} {string insert abc 1 X} aXbc -tcl 9.0
test {a child interpreter follows the release of its parent/4 8.6} {interp create -safe -tcl 9.1 -- c; list [interp issafe c] [c eval info tclversion]} {1 9.1} -tcl 8.6 -allow interp -ztcl {interp create -tcl is an option of ztcl}
test {a child interpreter follows the release of its parent/4 9.1} {interp create -safe -tcl 9.1 -- c; list [interp issafe c] [c eval info tclversion]} {1 9.1} -tcl 9.1 -allow interp
test {a child interpreter follows the release of its parent/5 8.6} {interp create -tcl 9.2 c} -error {bad Tcl version "9.2": must be 8.6, 9.0, or 9.1} -tcl 8.6 -allow interp -ztcl {interp create -tcl is an option of ztcl}
test {a child interpreter follows the release of its parent/5 9.1} {interp create -tcl 9.2 c} -error {bad Tcl version "9.2": must be 8.6, 9.0, or 9.1} -tcl 9.1 -allow interp
test {a child interpreter follows the release of its parent/6 8.6} {interp create -bad c} -error {bad option "-bad": must be -safe or --} -tcl 8.6 -allow interp
test {a child interpreter follows the release of its parent/6 9.1} {interp create -bad c} -error {bad option "-bad": must be -safe or --} -tcl 9.1 -allow interp

test {subcommands of Tcl 9.1/1 8.6} {string insert abc 1 X} -error {unknown or ambiguous subcommand "insert": must be bytelength, cat, compare, equal, first, index, is, last, length, map, match, range, repeat, replace, reverse, tolower, totitle, toupper, trim, trimleft, trimright, wordend, or wordstart} -tcl 8.6
test {subcommands of Tcl 9.1/1 9.1} {string insert abc 1 X} aXbc -tcl 9.1
test {subcommands of Tcl 9.1/2 8.6} {list [string insert abc end X] [string insert abc 10 X] [string insert abc -1 X] [string insert abc end-1 X]} -error {unknown or ambiguous subcommand "insert": must be bytelength, cat, compare, equal, first, index, is, last, length, map, match, range, repeat, replace, reverse, tolower, totitle, toupper, trim, trimleft, trimright, wordend, or wordstart} -tcl 8.6
test {subcommands of Tcl 9.1/2 9.1} {list [string insert abc end X] [string insert abc 10 X] [string insert abc -1 X] [string insert abc end-1 X]} {abcX abcX Xabc abXc} -tcl 9.1
test {subcommands of Tcl 9.1/3 8.6} {string bytelength abc} 3 -tcl 8.6
test {subcommands of Tcl 9.1/3 9.1} {string bytelength abc} -error {unknown or ambiguous subcommand "bytelength": must be cat, compare, equal, first, index, insert, is, last, length, map, match, range, repeat, replace, reverse, tolower, totitle, toupper, trim, trimleft, trimright, wordend, or wordstart} -tcl 9.1
test {subcommands of Tcl 9.1/4 8.6} {list [string is dict {a b}] [string is dict a]} -error {bad class "dict": must be alnum, alpha, ascii, control, boolean, digit, double, entier, false, graph, integer, list, lower, print, punct, space, true, upper, wideinteger, wordchar, or xdigit} -tcl 8.6
test {subcommands of Tcl 9.1/4 9.1} {list [string is dict {a b}] [string is dict a]} {1 0} -tcl 9.1
test {subcommands of Tcl 9.1/5 8.6} {list [dict getdef {a 1} b 9] [dict getwithdefault {a 1} a 9] [dict getdef {a {b 2}} a b 0]} -error {unknown or ambiguous subcommand "getdef": must be append, create, exists, filter, for, get, incr, info, keys, lappend, map, merge, remove, replace, set, size, unset, update, values, or with} -tcl 8.6
test {subcommands of Tcl 9.1/5 9.1} {list [dict getdef {a 1} b 9] [dict getwithdefault {a 1} a 9] [dict getdef {a {b 2}} a b 0]} {9 1 2} -tcl 9.1
test {subcommands of Tcl 9.1/6 8.6} {dict getdef {a 1} a} -error {unknown or ambiguous subcommand "getdef": must be append, create, exists, filter, for, get, incr, info, keys, lappend, map, merge, remove, replace, set, size, unset, update, values, or with} -tcl 8.6
test {subcommands of Tcl 9.1/6 9.1} {dict getdef {a 1} a} -error {wrong # args: should be "dict getdef dictionary ?key ...? key default"} -tcl 9.1
test {subcommands of Tcl 9.1/7 8.6} {array set B {x 1 y 2}; set r {}; array for {k v} B {lappend r $k $v}; set r} -error {unknown or ambiguous subcommand "for": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/7 9.1} {array set B {x 1 y 2}; set r {}; array for {k v} B {lappend r $k $v}; set r} {x 1 y 2} -tcl 9.1
test {subcommands of Tcl 9.1/8 8.6} {array for {k v} nosuch {}} -error {unknown or ambiguous subcommand "for": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/8 9.1} {array for {k v} nosuch {}} -error {"nosuch" isn't an array} -tcl 9.1
test {subcommands of Tcl 9.1/9 8.6} {array set A {x 1}; array default set A 0; list $A(x) $A(y) [info exists A(y)] [array size A] [array get A]} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/9 9.1} {array set A {x 1}; array default set A 0; list $A(x) $A(y) [info exists A(y)] [array size A] [array get A]} {1 0 0 1 {x 1}} -tcl 9.1
test {subcommands of Tcl 9.1/10 8.6} {array default set B 7; incr B(k); lappend B(l) 2; list $B(k) $B(l) [array default get B] [array default exists B]} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/10 9.1} {array default set B 7; incr B(k); lappend B(l) 2; list $B(k) $B(l) [array default get B] [array default exists B]} {8 {7 2} 7 1} -tcl 9.1
test {subcommands of Tcl 9.1/11 8.6} {array set C {}; array default set C {a b}; upvar 0 C(z) z; proc p {} {global C; set C(w)}; list $z [p] [dict set C(d) k v]} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/11 9.1} {array set C {}; array default set C {a b}; upvar 0 C(z) z; proc p {} {global C; set C(w)}; list $z [p] [dict set C(d) k v]} {{a b} {a b} {a b k v}} -tcl 9.1
test {subcommands of Tcl 9.1/12 8.6} {array set D {}; array default set D 1; array default unset D; list [array default exists D] [catch {set D(x)}]} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/12 9.1} {array set D {}; array default set D 1; array default unset D; list [array default exists D] [catch {set D(x)}]} {0 1} -tcl 9.1
test {subcommands of Tcl 9.1/13 8.6} {array set E {}; array default get E} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/13 9.1} {array set E {}; array default get E} -error {array has no default value} -tcl 9.1
test {subcommands of Tcl 9.1/14 8.6} {set F 1; array default set F 2} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/14 9.1} {set F 1; array default set F 2} -error {can't array default set "F": variable isn't array} -tcl 9.1
test {subcommands of Tcl 9.1/15 8.6} {array default get nosuch} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/15 9.1} {array default get nosuch} -error {"nosuch" isn't an array} -tcl 9.1
test {subcommands of Tcl 9.1/16 8.6} {array default bogus a} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/16 9.1} {array default bogus a} -error {bad option "bogus": must be get, set, exists, or unset} -tcl 9.1
test {subcommands of Tcl 9.1/17 8.6} {array default set a} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/17 9.1} {array default set a} -error {wrong # args: should be "::tcl::array::default set arrayName value"} -tcl 9.1
test {subcommands of Tcl 9.1/18 8.6} {array set G {}; array default set G 4; trace add variable G read {apply {args {}}}; set G(q)} -error {unknown or ambiguous subcommand "default": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} -tcl 8.6
test {subcommands of Tcl 9.1/18 9.1} {array set G {}; array default set G 4; trace add variable G read {apply {args {}}}; set G(q)} 4 -tcl 9.1

test {variable names in namespace eval/1 8.6} {set g 1; namespace eval q {set g}} 1 -tcl 8.6
test {variable names in namespace eval/1 9.1} {set g 1; namespace eval q {set g}} -error {can't read "g": no such variable} -tcl 9.1
test {variable names in namespace eval/2 8.6} {set g 1; namespace eval q {set g 2}; list $g [info exists q::g]} {2 0} -tcl 8.6
test {variable names in namespace eval/2 9.1} {set g 1; namespace eval q {set g 2}; list $g [info exists q::g]} {1 1} -tcl 9.1
test {variable names in namespace eval/3 8.6} {namespace eval a {}; set a::v 5; namespace eval q {set a::v}} 5 -tcl 8.6
test {variable names in namespace eval/3 9.1} {namespace eval a {}; set a::v 5; namespace eval q {set a::v}} -error {can't read "a::v": no such variable} -tcl 9.1
test {variable names in namespace eval/4 8.6} {namespace eval q {incr h}; list [info exists ::h] [info exists q::h]} {0 1} -tcl 8.6
test {variable names in namespace eval/4 9.1} {namespace eval q {incr h}; list [info exists ::h] [info exists q::h]} {0 1} -tcl 9.1
test {variable names in namespace eval/5 8.6} {set g 1; proc p {} {set ::g}; p} 1 -tcl 8.6
test {variable names in namespace eval/5 9.1} {set g 1; proc p {} {set ::g}; p} 1 -tcl 9.1

test {numbers with a leading zero/1 8.6} {expr {010}} 8 -tcl 8.6
test {numbers with a leading zero/1 9.1} {expr {010}} 10 -tcl 9.1
test {numbers with a leading zero/2 8.6} {expr {0o10}} 8 -tcl 8.6
test {numbers with a leading zero/2 9.1} {expr {0o10}} 8 -tcl 9.1
test {numbers with a leading zero/3 8.6} {expr {08 + 1}} -error {invalid bareword "08"
in expression "08 + 1";
should be "$08" or "{08}" or "08(...)" or ... (invalid octal number?)} -tcl 8.6
test {numbers with a leading zero/3 9.1} {expr {08 + 1}} 9 -tcl 9.1
test {numbers with a leading zero/4 8.6} {string is integer 08} 0 -tcl 8.6
test {numbers with a leading zero/4 9.1} {string is integer 08} 1 -tcl 9.1
test {numbers with a leading zero/5 8.6} {incr x 010} 8 -tcl 8.6
test {numbers with a leading zero/5 9.1} {incr x 010} 10 -tcl 9.1
test {numbers with a leading zero/6 8.6} {lindex {a b c d e f g h i j k} 010} i -tcl 8.6
test {numbers with a leading zero/6 9.1} {lindex {a b c d e f g h i j k} 010} k -tcl 9.1

test {tcl_precision is absent in Tcl 9.1/1 8.6} {set tcl_precision} 0 -tcl 8.6
test {tcl_precision is absent in Tcl 9.1/1 9.1} {set tcl_precision} -error {can't read "tcl_precision": no such variable} -tcl 9.1
test {tcl_precision is absent in Tcl 9.1/2 8.6} {info exists tcl_precision} 1 -tcl 8.6
test {tcl_precision is absent in Tcl 9.1/2 9.1} {info exists tcl_precision} 0 -tcl 9.1

# Tcl 8.6 has none of these encodings, and Tcl 9.1 has no
# `identity`, as in each tclsh.
test {the forms of Unicode with no table (ztcl#1640)/1 8.6} {binary encode hex [encoding convertto utf-16be "A\U0001F600"]} -error {unknown encoding "utf-16be"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/1 9.1} {binary encode hex [encoding convertto utf-16be "A\U0001F600"]} 0041d83dde00 -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/2 8.6} {binary encode hex [encoding convertto utf-32 "A\u3042"]} -error {unknown encoding "utf-32"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/2 9.1} {binary encode hex [encoding convertto utf-32 "A\u3042"]} 4100000042300000 -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/3 8.6} {binary encode hex [encoding convertto cesu-8 "\U0001F600"]} -error {unknown encoding "cesu-8"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/3 9.1} {binary encode hex [encoding convertto cesu-8 "\U0001F600"]} eda0bdedb880 -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/4 8.6} {binary encode hex [encoding convertto ucs-2 "\U0001F600"]} -error {unknown encoding "ucs-2"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/4 9.1} {binary encode hex [encoding convertto ucs-2 "\U0001F600"]} -error {unexpected character at index 0: 'U+01F600'} -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/5 8.6} {encoding convertfrom utf-16le "\x3d\xd8\x00\xde"} -error {unknown encoding "utf-16le"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/5 9.1} {encoding convertfrom utf-16le "\x3d\xd8\x00\xde"} 😀 -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/6 8.6} {binary encode hex [encoding convertto utf-16 "\u3042\udc00"]} -error {unknown encoding "utf-16"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/6 9.1} {binary encode hex [encoding convertto utf-16 "\u3042\udc00"]} -error {unexpected character at index 1: 'U+00DC00'} -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/7 8.6} {catch {encoding convertto utf-16 "\u3042\udc00"} m o; dict get $o -errorcode} {TCL LOOKUP ENCODING utf-16} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/7 9.1} {catch {encoding convertto utf-16 "\u3042\udc00"} m o; dict get $o -errorcode} {TCL ENCODING ILLEGALSEQUENCE 3} -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/8 8.6} {scan [encoding convertfrom utf-16 "\x41\x00\x00"] %c%c} -error {unknown encoding "utf-16"} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/8 9.1} {scan [encoding convertfrom utf-16 "\x41\x00\x00"] %c%c} -error {unexpected byte sequence starting at index 2: '\x00'} -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/9 8.6} {encoding convertto identity A} A -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/9 9.1} {encoding convertto identity A} -error {unknown encoding "identity"} -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/10 8.6} {list [expr {"utf-16" in [encoding names]}] [expr {"identity" in [encoding names]}]} {0 1} -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/10 9.1} {list [expr {"utf-16" in [encoding names]}] [expr {"identity" in [encoding names]}]} {1 0} -tcl 9.1 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/11 8.6} {binary encode hex [encoding convertto iso8859-1 "\u00e9\U0001F600"]} e93f -tcl 8.6 -allow channels
test {the forms of Unicode with no table (ztcl#1640)/11 9.1} {binary encode hex [encoding convertto iso8859-1 "\u00e9\U0001F600"]} -error {unexpected character at index 1: 'U+01F600'} -tcl 9.1 -allow channels

test {the fail index of convertto is a byte of the text (ztcl#1640)/1 8.6} {catch {encoding convertto iso8859-1 "\u00e9\U0001F600"} m o; dict get $o -errorcode} -error {key "-errorcode" not known in dictionary} -tcl 8.6 -allow channels
test {the fail index of convertto is a byte of the text (ztcl#1640)/1 9.1} {catch {encoding convertto iso8859-1 "\u00e9\U0001F600"} m o; dict get $o -errorcode} {TCL ENCODING ILLEGALSEQUENCE 2} -tcl 9.1 -allow channels
test {the fail index of convertto is a byte of the text (ztcl#1640)/2 8.6} {list [encoding convertto -failindex x iso8859-1 "\u00e9\U0001F600"] $x} -error {wrong # args: should be "encoding convertto ?encoding? data"} -tcl 8.6 -allow channels
test {the fail index of convertto is a byte of the text (ztcl#1640)/2 9.1} {list [encoding convertto -failindex x iso8859-1 "\u00e9\U0001F600"] $x} {é 2} -tcl 9.1 -allow channels

test {encoding profiles of Tcl 9.1/1 8.6} {string length [encoding convertfrom utf-8 "a\xffb"]} 3 -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/1 9.1} {string length [encoding convertfrom utf-8 "a\xffb"]} -error {unexpected byte sequence starting at index 1: '\xFF'} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/2 8.6} {catch {encoding convertfrom utf-8 "a\xffb"} m o; dict get $o -errorcode} -error {key "-errorcode" not known in dictionary} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/2 9.1} {catch {encoding convertfrom utf-8 "a\xffb"} m o; dict get $o -errorcode} {TCL ENCODING ILLEGALSEQUENCE 1} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/3 8.6} {encoding convertfrom -profile replace utf-8 "a\xffb"} -error {wrong # args: should be "encoding convertfrom ?encoding? data"} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/3 9.1} {encoding convertfrom -profile replace utf-8 "a\xffb"} a�b -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/4 8.6} {list [encoding convertfrom -failindex i utf-8 "a\xffb"] $i} -error {wrong # args: should be "encoding convertfrom ?encoding? data"} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/4 9.1} {list [encoding convertfrom -failindex i utf-8 "a\xffb"] $i} {a 1} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/5 8.6} {encoding convertto ascii "a\u00e9"} a? -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/5 9.1} {encoding convertto ascii "a\u00e9"} -error {unexpected character at index 1: 'U+0000E9'} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/6 8.6} {list [encoding convertto -failindex j ascii "ab\u00e9c"] $j} -error {wrong # args: should be "encoding convertto ?encoding? data"} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/6 9.1} {list [encoding convertto -failindex j ascii "ab\u00e9c"] $j} {ab 2} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/7 8.6} {encoding convertfrom ascii "a\xe9"} aé -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/7 9.1} {encoding convertfrom ascii "a\xe9"} -error {unexpected byte sequence starting at index 1: '\xE9'} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/8 8.6} {encoding convertfrom -profile bogus utf-8 a} -error {wrong # args: should be "encoding convertfrom ?encoding? data"} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/8 9.1} {encoding convertfrom -profile bogus utf-8 a} -error {bad profile name "bogus": must be replace, strict, or tcl8} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/9 8.6} {encoding profiles} -error {unknown or ambiguous subcommand "profiles": must be convertfrom, convertto, dirs, names, or system} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/9 9.1} {encoding profiles} {replace strict tcl8} -tcl 9.1 -allow channels
test {encoding profiles of Tcl 9.1/10 8.6} {encoding bogus} -error {unknown or ambiguous subcommand "bogus": must be convertfrom, convertto, dirs, names, or system} -tcl 8.6 -allow channels
test {encoding profiles of Tcl 9.1/10 9.1} {encoding bogus} -error {unknown or ambiguous subcommand "bogus": must be convertfrom, convertto, dirs, names, profiles, system, or user} -tcl 9.1 -allow channels

test {switch -integer of Tcl 9.1/1 8.6} {switch -integer 0x10 16 {set r a} default {set r b}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/1 9.1} {switch -integer 0x10 16 {set r a} default {set r b}} a -tcl 9.1
test {switch -integer of Tcl 9.1/2 8.6} {switch -integer 10 010 {set r a} default {set r b}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/2 9.1} {switch -integer 10 010 {set r a} default {set r b}} a -tcl 9.1
test {switch -integer of Tcl 9.1/3 8.6} {switch -integer -- 2 {1 {set r a} 2 {set r b}}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/3 9.1} {switch -integer -- 2 {1 {set r a} 2 {set r b}}} b -tcl 9.1
test {switch -integer of Tcl 9.1/4 8.6} {switch -integer abc default {set r d}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/4 9.1} {switch -integer abc default {set r d}} -error {expected integer but got "abc"} -tcl 9.1
test {switch -integer of Tcl 9.1/5 8.6} {switch -integer 5 abc {set r a} 5 {set r b}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/5 9.1} {switch -integer 5 abc {set r a} 5 {set r b}} -error {expected integer but got "abc"} -tcl 9.1
test {switch -integer of Tcl 9.1/6 8.6} {switch -integer 1 1 {set r a} abc {set r b}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/6 9.1} {switch -integer 1 1 {set r a} abc {set r b}} a -tcl 9.1
test {switch -integer of Tcl 9.1/7 8.6} {switch -integer 9223372036854775808 1 {}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/7 9.1} {switch -integer 9223372036854775808 1 {}} -error {integer value too large to represent} -tcl 9.1
test {switch -integer of Tcl 9.1/8 8.6} {switch -integer -nocase 1 1 {set r a}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/8 9.1} {switch -integer -nocase 1 1 {set r a}} -error {-nocase option cannot be used with -integer option} -tcl 9.1
test {switch -integer of Tcl 9.1/9 8.6} {switch -integer -exact 1 1 {set r a}} -error {bad option "-integer": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} -tcl 8.6
test {switch -integer of Tcl 9.1/9 9.1} {switch -integer -exact 1 1 {set r a}} -error {bad option "-exact": -integer option already found} -tcl 9.1
test {switch -integer of Tcl 9.1/10 8.6} {switch -i 1 1 {set r a}} -error {-indexvar option requires -regexp option} -tcl 8.6
test {switch -integer of Tcl 9.1/10 9.1} {switch -i 1 1 {set r a}} -error {ambiguous option "-i": must be -exact, -glob, -indexvar, -integer, -matchvar, -nocase, -regexp, or --} -tcl 9.1

test {the math functions and commands of Tcl 9.1/1 8.6} {expr {trunc(-2.5)}} -error {invalid command name "tcl::mathfunc::trunc"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/1 9.1} {expr {trunc(-2.5)}} -2.0 -tcl 9.1
test {the math functions and commands of Tcl 9.1/2 8.6} {expr {log2(8) + cbrt(8) + exp2(3)}} -error {invalid command name "tcl::mathfunc::log2"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/2 9.1} {expr {log2(8) + cbrt(8) + exp2(3)}} 13.0 -tcl 9.1
test {the math functions and commands of Tcl 9.1/3 8.6} {expr {gamma(27)}} -error {invalid command name "tcl::mathfunc::gamma"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/3 9.1} {expr {gamma(27)}} 4.0329146112660565e+26 -tcl 9.1
test {the math functions and commands of Tcl 9.1/4 8.6} {expr {erf(1)}} -error {invalid command name "tcl::mathfunc::erf"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/4 9.1} {expr {erf(1)}} 0.8427007929497149 -tcl 9.1
test {the math functions and commands of Tcl 9.1/5 8.6} {expr {ldexp(1, 2**31)}} -error {invalid command name "tcl::mathfunc::ldexp"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/5 9.1} {expr {ldexp(1, 2**31)}} 0.0 -tcl 9.1
test {the math functions and commands of Tcl 9.1/6 8.6} {expr {ldexp(1, 1.5)}} -error {invalid command name "tcl::mathfunc::ldexp"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/6 9.1} {expr {ldexp(1, 1.5)}} -error {expected integer but got "1.5"} -tcl 9.1
test {the math functions and commands of Tcl 9.1/7 8.6} {expr {isnan(NaN) + isinf(10**400) + signbit(-(10**30))}} -error {invalid command name "tcl::mathfunc::isnan"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/7 9.1} {expr {isnan(NaN) + isinf(10**400) + signbit(-(10**30))}} 3 -tcl 9.1
test {the math functions and commands of Tcl 9.1/8 8.6} {expr {trunc(NaN)}} -error {invalid command name "tcl::mathfunc::trunc"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/8 9.1} {expr {trunc(NaN)}} -error {floating point value is Not a Number} -tcl 9.1
test {the math functions and commands of Tcl 9.1/9 8.6} {expr {log2(-1)}} -error {invalid command name "tcl::mathfunc::log2"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/9 9.1} {expr {log2(-1)}} -error {domain error: argument not in valid range} -tcl 9.1
test {the math functions and commands of Tcl 9.1/10 8.6} {expr {fma(1, 2)}} -error {invalid command name "tcl::mathfunc::fma"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/10 9.1} {expr {fma(1, 2)}} -error {not enough arguments for math function "fma"} -tcl 9.1
test {the math functions and commands of Tcl 9.1/11 8.6} {divmod -7 2} -error {invalid command name "divmod"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/11 9.1} {divmod -7 2} {-4 1} -tcl 9.1
test {the math functions and commands of Tcl 9.1/12 8.6} {divmod 1000000000000000000000000000000 7} -error {invalid command name "divmod"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/12 9.1} {divmod 1000000000000000000000000000000 7} {142857142857142857142857142857 1} -tcl 9.1
test {the math functions and commands of Tcl 9.1/13 8.6} {divmod 7 2.0} -error {invalid command name "divmod"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/13 9.1} {divmod 7 2.0} -error {divisor must be an integer} -tcl 9.1
test {the math functions and commands of Tcl 9.1/14 8.6} {list [frexp 10] [modf -2.5] [remquo 6 4] [fpclassify 1e-310]} -error {invalid command name "frexp"} -tcl 8.6
test {the math functions and commands of Tcl 9.1/14 9.1} {list [frexp 10] [modf -2.5] [remquo 6 4] [fpclassify 1e-310]} {{0.625 4} {-2.0 -0.5} {-2.0 2} subnormal} -tcl 9.1

test {the string order operators and the comments of expr in Tcl 9.1/1 8.6} {expr {"a" lt "b"}} -error {invalid bareword "lt"
in expression ""a" lt "b"";
should be "$lt" or "{lt}" or "lt(...)" or ...} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/1 9.1} {expr {"a" lt "b"}} 1 -tcl 9.1
test {the string order operators and the comments of expr in Tcl 9.1/2 8.6} {list [expr {10 lt 9}] [expr {"a" le "a"}] [expr {"b" gt "a"}] [expr {"a" ge "b"}]} -error {invalid bareword "lt"
in expression "10 lt 9";
should be "$lt" or "{lt}" or "lt(...)" or ...} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/2 9.1} {list [expr {10 lt 9}] [expr {"a" le "a"}] [expr {"b" gt "a"}] [expr {"a" ge "b"}]} {1 1 1 0} -tcl 9.1
test {the string order operators and the comments of expr in Tcl 9.1/3 8.6} {expr {"b" lt "a" == 0}} -error {invalid bareword "lt"
in expression ""b" lt "a" == 0";
should be "$lt" or "{lt}" or "lt(...)" or ...} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/3 9.1} {expr {"b" lt "a" == 0}} 1 -tcl 9.1
test {the string order operators and the comments of expr in Tcl 9.1/4 8.6} {tcl::mathop::lt a b c} -error {invalid command name "tcl::mathop::lt"} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/4 9.1} {tcl::mathop::lt a b c} 1 -tcl 9.1
test {the string order operators and the comments of expr in Tcl 9.1/5 8.6} {tcl::mathop::ge c b b} -error {invalid command name "tcl::mathop::ge"} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/5 9.1} {tcl::mathop::ge c b b} 1 -tcl 9.1
test {the string order operators and the comments of expr in Tcl 9.1/6 8.6} {expr {1 + # one
 2}} -error {invalid character "#"
in expression "1 + # one
 2"} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/6 9.1} {expr {1 + # one
 2}} 3 -tcl 9.1
test {the string order operators and the comments of expr in Tcl 9.1/7 8.6} {expr {1 lt}} -error {invalid bareword "lt"
in expression "1 lt";
should be "$lt" or "{lt}" or "lt(...)" or ...} -tcl 8.6
test {the string order operators and the comments of expr in Tcl 9.1/7 9.1} {expr {1 lt}} -error {missing operand at _@_
in expression "1 lt_@_"} -tcl 9.1

test {the number forms 0d10 and 1_000 of Tcl 9.1/1 8.6} {expr {1_000 + 0d10}} -error {invalid bareword "1_000"
in expression "1_000 + 0d10";
should be "$1_000" or "{1_000}" or "1_000(...)" or ...} -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/1 9.1} {expr {1_000 + 0d10}} 1010 -tcl 9.1
test {the number forms 0d10 and 1_000 of Tcl 9.1/2 8.6} {set x 0; incr x 1_0} -error {expected integer but got "1_0"} -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/2 9.1} {set x 0; incr x 1_0} 10 -tcl 9.1
test {the number forms 0d10 and 1_000 of Tcl 9.1/3 8.6} {string is double 1_0.5} 0 -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/3 9.1} {string is double 1_0.5} 1 -tcl 9.1
test {the number forms 0d10 and 1_000 of Tcl 9.1/4 8.6} {lindex {a b c} 0d1} -error {bad index "0d1": must be integer?[+-]integer? or end?[+-]integer?} -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/4 9.1} {lindex {a b c} 0d1} b -tcl 9.1
test {the number forms 0d10 and 1_000 of Tcl 9.1/5 8.6} {expr {"0x1_0" + 1}} -error {can't use non-numeric string as operand of "+"} -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/5 9.1} {expr {"0x1_0" + 1}} 17 -tcl 9.1
test {the number forms 0d10 and 1_000 of Tcl 9.1/6 8.6} {string is entier 1_000_000_000_000_000_000_000} 0 -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/6 9.1} {string is entier 1_000_000_000_000_000_000_000} 1 -tcl 9.1
test {the number forms 0d10 and 1_000 of Tcl 9.1/7 8.6} {list [string is integer 1_] [string is integer _1] [string is integer 0x_1] [string is integer 1__0]} {0 0 0 0} -tcl 8.6
test {the number forms 0d10 and 1_000 of Tcl 9.1/7 9.1} {list [string is integer 1_] [string is integer _1] [string is integer 0x_1] [string is integer 1__0]} {0 0 0 1} -tcl 9.1

test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/1 8.6} {lsearch -subindices -index 1 -inline {{x 1} {y 2}} 2} {y 2} -tcl 8.6
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/1 9.1} {lsearch -subindices -index 1 -inline {{x 1} {y 2}} 2} 2 -tcl 9.1
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/2 8.6} {lsearch -subindices -index {1 0} -inline {{x {1 a}}} 1} {x {1 a}} -tcl 8.6
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/2 9.1} {lsearch -subindices -index {1 0} -inline {{x {1 a}}} 1} 1 -tcl 9.1
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/3 8.6} {lsearch -subindices -index 1 -all -inline {{x 1} {y 2}} *} {1 2} -tcl 8.6
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/3 9.1} {lsearch -subindices -index 1 -all -inline {{x 1} {y 2}} *} {1 2} -tcl 9.1
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/4 8.6} {lsearch -subindices -index 1 {{x 1} {y 2}} 2} {1 1} -tcl 8.6
test {lsearch -subindices -inline gives the whole element in 8.6 with no -all/4 9.1} {lsearch -subindices -index 1 {{x 1} {y 2}} 2} {1 1} -tcl 9.1

test {lset: an index past the end in each release, and an add at each level/1 8.6} {set l {a b}; catch {lset l 5 c} m o; list $m [dict get $o -errorcode]} {{list index out of range} {TCL OPERATION LSET BADINDEX}} -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/1 9.1} {set l {a b}; catch {lset l 5 c} m o; list $m [dict get $o -errorcode]} {{index "5" out of range} {TCL VALUE INDEX OUTOFRANGE}} -tcl 9.1
test {lset: an index past the end in each release, and an add at each level/2 8.6} {set l {a b}; catch {lset l end+2 c} m; set m} {list index out of range} -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/2 9.1} {set l {a b}; catch {lset l end+2 c} m; set m} {index "end+2" out of range} -tcl 9.1
test {lset: an index past the end in each release, and an add at each level/3 8.6} {set l {a {b c}}; catch {lset l 1 3 x} m; set m} {list index out of range} -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/3 9.1} {set l {a {b c}}; catch {lset l 1 3 x} m; set m} {index "3" out of range} -tcl 9.1
test {lset: an index past the end in each release, and an add at each level/4 8.6} {set l {a b c}; lset l 3 0 c} {a b c c} -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/4 9.1} {set l {a b c}; lset l 3 0 c} {a b c c} -tcl 9.1
test {lset: an index past the end in each release, and an add at each level/5 8.6} {set l {a {b c}}; lset l 1 2 0 x} {a {b c x}} -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/5 9.1} {set l {a {b c}}; lset l 1 2 0 x} {a {b c x}} -tcl 9.1
test {lset: an index past the end in each release, and an add at each level/6 8.6} {set l {}; lset l 0 0 0 x} x -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/6 9.1} {set l {}; lset l 0 0 0 x} x -tcl 9.1
test {lset: an index past the end in each release, and an add at each level/7 8.6} {set l {a}; lset l {1 0} x} {a x} -tcl 8.6
test {lset: an index past the end in each release, and an add at each level/7 9.1} {set l {a}; lset l {1 0} x} {a x} -tcl 9.1

test {string last and a bad regular expression: the messages of each release/1 8.6} {string last a} -error {wrong # args: should be "string last needleString haystackString ?startIndex?"} -tcl 8.6
test {string last and a bad regular expression: the messages of each release/1 9.1} {string last a} -error {wrong # args: should be "string last needleString haystackString ?lastIndex?"} -tcl 9.1
test {string last and a bad regular expression: the messages of each release/2 8.6} {string first a} -error {wrong # args: should be "string first needleString haystackString ?startIndex?"} -tcl 8.6
test {string last and a bad regular expression: the messages of each release/2 9.1} {string first a} -error {wrong # args: should be "string first needleString haystackString ?startIndex?"} -tcl 9.1
test {string last and a bad regular expression: the messages of each release/3 8.6} {regexp {(} x} -error {couldn't compile regular expression pattern: parentheses () not balanced} -tcl 8.6
test {string last and a bad regular expression: the messages of each release/3 9.1} {regexp {(} x} -error {cannot compile regular expression pattern: parentheses () not balanced} -tcl 9.1
test {string last and a bad regular expression: the messages of each release/4 8.6} {regsub {(} x y} -error {couldn't compile regular expression pattern: parentheses () not balanced} -tcl 8.6
test {string last and a bad regular expression: the messages of each release/4 9.1} {regsub {(} x y} -error {cannot compile regular expression pattern: parentheses () not balanced} -tcl 9.1
test {string last and a bad regular expression: the messages of each release/5 8.6} {lsearch -regexp {a} (} -error {couldn't compile regular expression pattern: parentheses () not balanced} -tcl 8.6
test {string last and a bad regular expression: the messages of each release/5 9.1} {lsearch -regexp {a} (} -error {cannot compile regular expression pattern: parentheses () not balanced} -tcl 9.1

test {dict map, dict incr, and string map -nocase as in Tcl/1 8.6} {dict map {k v} {a 1} {set k z; set v}} {z 1} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/1 9.1} {dict map {k v} {a 1} {set k z; set v}} {z 1} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/2 8.6} {dict map {k v} {a 1 b 2} {set k z}} {z z} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/2 9.1} {dict map {k v} {a 1 b 2} {set k z}} {z z} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/3 8.6} {dict map {k v} {a 1 b 2} {if {$k eq "a"} continue; set v}} {b 2} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/3 9.1} {dict map {k v} {a 1 b 2} {if {$k eq "a"} continue; set v}} {b 2} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/4 8.6} {dict map {k v} {a 1 b 2} {unset k; set v}} -error {can't read "k": no such variable} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/4 9.1} {dict map {k v} {a 1 b 2} {unset k; set v}} -error {can't read "k": no such variable} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/5 8.6} {set d {}; dict incr d m 0x10} {m 0x10} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/5 9.1} {set d {}; dict incr d m 0x10} {m 0x10} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/6 8.6} {set d {}; dict incr d m 010} {m 010} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/6 9.1} {set d {}; dict incr d m 010} {m 010} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/7 8.6} {set d {}; dict incr d m} {m 1} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/7 9.1} {set d {}; dict incr d m} {m 1} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/8 8.6} {set d {}; dict incr d m 0x10; dict incr d m} {m 17} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/8 9.1} {set d {}; dict incr d m 0x10; dict incr d m} {m 17} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/9 8.6} {set d {m 1}; dict incr d m 0x10} {m 17} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/9 9.1} {set d {m 1}; dict incr d m 0x10} {m 17} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/10 8.6} {set d {}; dict incr d m abc} -error {expected integer but got "abc"} -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/10 9.1} {set d {}; dict incr d m abc} -error {expected integer but got "abc"} -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/11 8.6} {string map -nocase {é E} É} E -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/11 9.1} {string map -nocase {é E} É} E -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/12 8.6} {string map -nocase {Σ x} σς} xς -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/12 9.1} {string map -nocase {Σ x} σς} xς -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/13 8.6} {string map -nocase {ǅ x} ǆǄ} xx -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/13 9.1} {string map -nocase {ǅ x} ǆǄ} xx -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/14 8.6} {string map -nocase {ab X} aBAbc} XXc -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/14 9.1} {string map -nocase {ab X} aBAbc} XXc -tcl 9.1
test {dict map, dict incr, and string map -nocase as in Tcl/15 8.6} {string map -nocase {é E} aéÉb} aEEb -tcl 8.6
test {dict map, dict incr, and string map -nocase as in Tcl/15 9.1} {string map -nocase {é E} aéÉb} aEEb -tcl 9.1

test {the messages of an operand of the wrong type name the value and the side in 9.1/1 8.6} {catch {expr {"ten" + 1}} m o; list $m [dict get $o -errorcode]} {{can't use non-numeric string as operand of "+"} {ARITH DOMAIN {non-numeric string}}} -tcl 8.6
test {the messages of an operand of the wrong type name the value and the side in 9.1/1 9.1} {catch {expr {"ten" + 1}} m o; list $m [dict get $o -errorcode]} {{cannot use non-numeric string "ten" as left operand of "+"} {ARITH DOMAIN {non-numeric string}}} -tcl 9.1
test {the messages of an operand of the wrong type name the value and the side in 9.1/2 8.6} {catch {expr {1 - "ten"}} m; set m} {can't use non-numeric string as operand of "-"} -tcl 8.6
test {the messages of an operand of the wrong type name the value and the side in 9.1/2 9.1} {catch {expr {1 - "ten"}} m; set m} {cannot use non-numeric string "ten" as right operand of "-"} -tcl 9.1
test {the messages of an operand of the wrong type name the value and the side in 9.1/3 8.6} {catch {expr {!"x"}} m; set m} {can't use non-numeric string as operand of "!"} -tcl 8.6
test {the messages of an operand of the wrong type name the value and the side in 9.1/3 9.1} {catch {expr {!"x"}} m; set m} {cannot use non-numeric string "x" as operand of "!"} -tcl 9.1
test {the messages of an operand of the wrong type name the value and the side in 9.1/4 8.6} {catch {expr {7.0 % 2}} m o; list $m [dict get $o -errorcode]} {{can't use floating-point value as operand of "%"} {ARITH DOMAIN {floating-point value}}} -tcl 8.6
test {the messages of an operand of the wrong type name the value and the side in 9.1/4 9.1} {catch {expr {7.0 % 2}} m o; list $m [dict get $o -errorcode]} {{cannot use floating-point value "7.0" as left operand of "%"} {ARITH DOMAIN {floating-point value}}} -tcl 9.1
test {the messages of an operand of the wrong type name the value and the side in 9.1/5 8.6} {set a {1 + 1}; catch {expr {$a * 2}} m o; list $m [dict get $o -errorcode]} {{can't use non-numeric string as operand of "*"} {ARITH DOMAIN {non-numeric string}}} -tcl 8.6
test {the messages of an operand of the wrong type name the value and the side in 9.1/5 9.1} {set a {1 + 1}; catch {expr {$a * 2}} m o; list $m [dict get $o -errorcode]} {{cannot use a list as left operand of "*"} {ARITH DOMAIN list}} -tcl 9.1
test {the messages of an operand of the wrong type name the value and the side in 9.1/6 8.6} {catch {expr {"" + 1}} m; set m} {can't use empty string as operand of "+"} -tcl 8.6
test {the messages of an operand of the wrong type name the value and the side in 9.1/6 9.1} {catch {expr {"" + 1}} m; set m} {cannot use non-numeric string "" as left operand of "+"} -tcl 9.1

test {file pathtype of a path with a leading ~: Tcl 8.6 expands it, Tcl 9.1 does not 8.6} {lmap p {~ ~/a ~nobody a/~} {file pathtype $p}} {absolute absolute absolute relative} -tcl 8.6 -allow file
test {file pathtype of a path with a leading ~: Tcl 8.6 expands it, Tcl 9.1 does not 9.1} {lmap p {~ ~/a ~nobody a/~} {file pathtype $p}} {relative relative relative relative} -tcl 9.1 -allow file

test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/1 8.6} {catch {set nod} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME nod} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/1 9.1} {catch {set nod} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME nod} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/2 8.6} {catch {set ::nod} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME ::nod} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/2 9.1} {catch {set ::nod} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME ::nod} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/3 8.6} {catch {set nod(x)} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME nod} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/3 9.1} {catch {set nod(x)} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME nod} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/4 8.6} {array set ar {a 1}; catch {set ar(zz)} m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/4 9.1} {array set ar {a 1}; catch {set ar(zz)} m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/5 8.6} {array set ar {a 1}; catch {set ar} m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/5 9.1} {array set ar {a 1}; catch {set ar} m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/6 8.6} {proc p {} {set nod}; catch p m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/6 9.1} {proc p {} {set nod}; catch p m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/7 8.6} {proc p {} {set nod(x)}; catch p m o; dict get $o -errorcode} {TCL LOOKUP VARNAME} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/7 9.1} {proc p {} {set nod(x)}; catch p m o; dict get $o -errorcode} {TCL LOOKUP VARNAME} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/8 8.6} {proc p {} {global nod; set nod}; catch p m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/8 9.1} {proc p {} {global nod; set nod}; catch p m o; dict get $o -errorcode} {TCL READ VARNAME} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/9 8.6} {catch {dict with nod {}} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME nod} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/9 9.1} {catch {dict with nod {}} m o; dict get $o -errorcode} {TCL LOOKUP VARNAME nod} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/10 8.6} {catch {lrepeat -1 a} m o; dict get $o -errorcode} {TCL OPERATION LREPEAT NEGARG} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/10 9.1} {catch {lrepeat -1 a} m o; dict get $o -errorcode} {TCL OPERATION LREPEAT NEGARG} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/11 8.6} {catch {lsearch -bogus {a} a} m o; dict get $o -errorcode} {TCL LOOKUP INDEX option -bogus} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/11 9.1} {catch {lsearch -bogus {a} a} m o; dict get $o -errorcode} {TCL LOOKUP INDEX option -bogus} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/12 8.6} {catch {lsearch -sorted -bisect -all {a b} a} m o; dict get $o -errorcode} {TCL OPERATION LSEARCH BAD_OPTION_MIX} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/12 9.1} {catch {lsearch -sorted -bisect -all {a b} a} m o; dict get $o -errorcode} {TCL OPERATION LSEARCH BAD_OPTION_MIX} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/13 8.6} {catch {lsort -bogus {a}} m o; dict get $o -errorcode} {TCL LOOKUP INDEX option -bogus} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/13 9.1} {catch {lsort -bogus {a}} m o; dict get $o -errorcode} {TCL LOOKUP INDEX option -bogus} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/14 8.6} {catch {lsort -real {1 x}} m o; dict get $o -errorcode} {TCL VALUE NUMBER} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/14 9.1} {catch {lsort -real {1 x}} m o; dict get $o -errorcode} {TCL VALUE NUMBER} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/15 8.6} {catch {lsort -index 1 {{a 1} {b}}} m o; dict get $o -errorcode} {TCL OPERATION LSORT INDEXFAILED} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/15 9.1} {catch {lsort -index 1 {{a 1} {b}}} m o; dict get $o -errorcode} {TCL OPERATION LSORT INDEXFAILED} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/16 8.6} {catch {lsort -stride 3 {a b}} m o; dict get $o -errorcode} {TCL OPERATION LSORT BADSTRIDE} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/16 9.1} {catch {lsort -stride 3 {a b}} m o; dict get $o -errorcode} {TCL OPERATION LSORT BADSTRIDE} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/17 8.6} {catch {foreach {} {1} {}} m o; dict get $o -errorcode} {TCL OPERATION FOREACH NEEDVARS} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/17 9.1} {catch {foreach {} {1} {}} m o; dict get $o -errorcode} {TCL OPERATION FOREACH NEEDVARS} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/18 8.6} {catch {lmap {} {1} {set x}} m o; dict get $o -errorcode} {TCL OPERATION LMAP NEEDVARS} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/18 9.1} {catch {lmap {} {1} {set x}} m o; dict get $o -errorcode} {TCL OPERATION LMAP NEEDVARS} -tcl 9.1
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/19 8.6} {catch {array nope a} m o; dict get $o -errorcode} {TCL LOOKUP SUBCOMMAND nope} -tcl 8.6
test {the -errorcode of variable reads, lrepeat, lsearch, lsort, foreach, lmap, array, and encoding/19 9.1} {catch {array nope a} m o; dict get $o -errorcode} {TCL LOOKUP SUBCOMMAND nope} -tcl 9.1

test {a number error says a list for a list of more than one element in Tcl 9/1 8.6} {incr x [list 1 2]} -error {expected integer but got "1 2"} -tcl 8.6
test {a number error says a list for a list of more than one element in Tcl 9/1 9.1} {incr x [list 1 2]} -error {expected integer but got a list} -tcl 9.1
test {a number error says a list for a list of more than one element in Tcl 9/2 8.6} {set a {0x50 0x51}; incr x $a} -error {expected integer but got "0x50 0x51"} -tcl 8.6
test {a number error says a list for a list of more than one element in Tcl 9/2 9.1} {set a {0x50 0x51}; incr x $a} -error {expected integer but got a list} -tcl 9.1
test {a number error says a list for a list of more than one element in Tcl 9/3 8.6} {incr x 1a} -error {expected integer but got "1a"} -tcl 8.6
test {a number error says a list for a list of more than one element in Tcl 9/3 9.1} {incr x 1a} -error {expected integer but got "1a"} -tcl 9.1
test {a number error says a list for a list of more than one element in Tcl 9/4 8.6} {incr x {  -  }} -error {expected integer but got "  -  "} -tcl 8.6
test {a number error says a list for a list of more than one element in Tcl 9/4 9.1} {incr x {  -  }} -error {expected integer but got "  -  "} -tcl 9.1
test {a number error says a list for a list of more than one element in Tcl 9/5 8.6} {incr x {}} -error {expected integer but got ""} -tcl 8.6
test {a number error says a list for a list of more than one element in Tcl 9/5 9.1} {incr x {}} -error {expected integer but got ""} -tcl 9.1

test {namespace which -variable falls back to the global variable only in Tcl 8.6 8.6} {set ::gx 1; namespace eval tw {variable v 2; list [namespace which -variable gx] [namespace which -variable v]}} {::gx ::tw::v} -tcl 8.6
test {namespace which -variable falls back to the global variable only in Tcl 8.6 9.1} {set ::gx 1; namespace eval tw {variable v 2; list [namespace which -variable gx] [namespace which -variable v]}} {{} ::tw::v} -tcl 9.1

test {lseq in Tcl 9.1/1 8.6} {lseq 5} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/1 9.1} {lseq 5} {0 1 2 3 4} -tcl 9.1
test {lseq in Tcl 9.1/2 8.6} {lseq 0} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/2 9.1} {lseq 0} {} -tcl 9.1
test {lseq in Tcl 9.1/3 8.6} {lseq 5 1} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/3 9.1} {lseq 5 1} {5 4 3 2 1} -tcl 9.1
test {lseq in Tcl 9.1/4 8.6} {lseq 1 to 5 by 2} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/4 9.1} {lseq 1 to 5 by 2} {1 3 5} -tcl 9.1
test {lseq in Tcl 9.1/5 8.6} {lseq 1 .. 5} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/5 9.1} {lseq 1 .. 5} {1 2 3 4 5} -tcl 9.1
test {lseq in Tcl 9.1/6 8.6} {lseq 1 count 4 3} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/6 9.1} {lseq 1 count 4 3} {1 4 7 10} -tcl 9.1
test {lseq in Tcl 9.1/7 8.6} {lseq 0 1 0.25} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/7 9.1} {lseq 0 1 0.25} {0.0 0.25 0.5 0.75 1.0} -tcl 9.1
test {lseq in Tcl 9.1/8 8.6} {lseq 0 1 0.1} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/8 9.1} {lseq 0 1 0.1} {0.0 0.1 0.2 0.3 0.4 0.5 0.6 0.7 0.8 0.9 1.0} -tcl 9.1
test {lseq in Tcl 9.1/9 8.6} {lseq 1.5 4} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/9 9.1} {lseq 1.5 4} {1.5 2.5 3.5} -tcl 9.1
test {lseq in Tcl 9.1/10 8.6} {lseq 1e3 1002} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/10 9.1} {lseq 1e3 1002} {1000.0 1001.0 1002.0} -tcl 9.1
test {lseq in Tcl 9.1/11 8.6} {lseq 5 1 -2} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/11 9.1} {lseq 5 1 -2} {5 3 1} -tcl 9.1
test {lseq in Tcl 9.1/12 8.6} {lseq 1 5 -1} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/12 9.1} {lseq 1 5 -1} {} -tcl 9.1
test {lseq in Tcl 9.1/13 8.6} {lseq 1 5 0} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/13 9.1} {lseq 1 5 0} 1 -tcl 9.1
test {lseq in Tcl 9.1/14 8.6} {lseq a} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/14 9.1} {lseq a} -error {expected number but got "a"} -tcl 9.1
test {lseq in Tcl 9.1/15 8.6} {lseq 1 to} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/15 9.1} {lseq 1 to} -error {missing "to" value.} -tcl 9.1
test {lseq in Tcl 9.1/16 8.6} {lseq 1 5 by} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/16 9.1} {lseq 1 5 by} -error {missing "by" value.} -tcl 9.1
test {lseq in Tcl 9.1/17 8.6} {lseq 1 2 3 4 5 6} -error {invalid command name "lseq"} -tcl 8.6
test {lseq in Tcl 9.1/17 9.1} {lseq 1 2 3 4 5 6} -error {wrong # args: should be "lseq n ??op? n ??by? n??"} -tcl 9.1

test {list commands of Tcl 9.1/1 8.6} {lsearch -sorted -stride 2 -index 1 -integer {a 1 b 3 c 5} 3} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {list commands of Tcl 9.1/1 9.1} {lsearch -sorted -stride 2 -index 1 -integer {a 1 b 3 c 5} 3} 2 -tcl 9.1
test {list commands of Tcl 9.1/2 8.6} {set l {a b c}; list [lpop l] $l} -error {invalid command name "lpop"} -tcl 8.6
test {list commands of Tcl 9.1/2 9.1} {set l {a b c}; list [lpop l] $l} {c {a b}} -tcl 9.1
test {list commands of Tcl 9.1/3 8.6} {set l {{a b} c}; list [lpop l 0 1] $l} -error {invalid command name "lpop"} -tcl 8.6
test {list commands of Tcl 9.1/3 9.1} {set l {{a b} c}; list [lpop l 0 1] $l} {b {a c}} -tcl 9.1
test {list commands of Tcl 9.1/4 8.6} {set l {}; lpop l} -error {invalid command name "lpop"} -tcl 8.6
test {list commands of Tcl 9.1/4 9.1} {set l {}; lpop l} -error {index "end" out of range} -tcl 9.1
test {list commands of Tcl 9.1/5 8.6} {set l {a b}; lpop l 5} -error {invalid command name "lpop"} -tcl 8.6
test {list commands of Tcl 9.1/5 9.1} {set l {a b}; lpop l 5} -error {index "5" out of range} -tcl 9.1
test {list commands of Tcl 9.1/6 8.6} lpop -error {invalid command name "lpop"} -tcl 8.6
test {list commands of Tcl 9.1/6 9.1} lpop -error {wrong # args: should be "lpop listvar ?index?"} -tcl 9.1
test {list commands of Tcl 9.1/7 8.6} {lremove {a b c d} 1 end} -error {invalid command name "lremove"} -tcl 8.6
test {list commands of Tcl 9.1/7 9.1} {lremove {a b c d} 1 end} {a c} -tcl 9.1
test {list commands of Tcl 9.1/8 8.6} {lremove {a b c d} 0 0 2} -error {invalid command name "lremove"} -tcl 8.6
test {list commands of Tcl 9.1/8 9.1} {lremove {a b c d} 0 0 2} {b d} -tcl 9.1
test {list commands of Tcl 9.1/9 8.6} {set l {a b c d}; ledit l 1 2 X Y Z; set l} -error {invalid command name "ledit"} -tcl 8.6
test {list commands of Tcl 9.1/9 9.1} {set l {a b c d}; ledit l 1 2 X Y Z; set l} {a X Y Z d} -tcl 9.1
test {list commands of Tcl 9.1/10 8.6} {set l {a b c d}; ledit l 1 0 X} -error {invalid command name "ledit"} -tcl 8.6
test {list commands of Tcl 9.1/10 9.1} {set l {a b c d}; ledit l 1 0 X} {a X b c d} -tcl 9.1
test {list commands of Tcl 9.1/11 8.6} {lfilter x {1 2 3 4} {expr {$x > 2}}} -error {invalid command name "lfilter"} -tcl 8.6
test {list commands of Tcl 9.1/11 9.1} {lfilter x {1 2 3 4} {expr {$x > 2}}} {3 4} -tcl 9.1
test {list commands of Tcl 9.1/12 8.6} {lfilter {a b} {1 2 3 4} {expr {$b == 4}}} -error {invalid command name "lfilter"} -tcl 8.6
test {list commands of Tcl 9.1/12 9.1} {lfilter {a b} {1 2 3 4} {expr {$b == 4}}} 3 -tcl 9.1

test {lsearch -stride of Tcl 9.1/1 8.6} {lsearch -stride 2 {a 1 b 2 c 3 b 4} b} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/1 9.1} {lsearch -stride 2 {a 1 b 2 c 3 b 4} b} 2 -tcl 9.1
test {lsearch -stride of Tcl 9.1/2 8.6} {lsearch -stride 2 -index 1 -inline {a 1 b 2 c 3 b 4} 2} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/2 9.1} {lsearch -stride 2 -index 1 -inline {a 1 b 2 c 3 b 4} 2} {b 2} -tcl 9.1
test {lsearch -stride of Tcl 9.1/3 8.6} {lsearch -stride 2 -all -inline {a 1 b 2 c 3 b 4} b} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/3 9.1} {lsearch -stride 2 -all -inline {a 1 b 2 c 3 b 4} b} {b 2 b 4} -tcl 9.1
test {lsearch -stride of Tcl 9.1/4 8.6} {lsearch -stride 2 -subindices -index 1 -all {a 1 b 2 c 3 b 4} *} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/4 9.1} {lsearch -stride 2 -subindices -index 1 -all {a 1 b 2 c 3 b 4} *} {1 3 5 7} -tcl 9.1
test {lsearch -stride of Tcl 9.1/5 8.6} {lsearch -stride 2 -subindices -index {1 0} {a {x y} b {z w}} z} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/5 9.1} {lsearch -stride 2 -subindices -index {1 0} {a {x y} b {z w}} z} {3 0} -tcl 9.1
test {lsearch -stride of Tcl 9.1/6 8.6} {lsearch -stride 2 -start 1 {b 1 b 2} b} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/6 9.1} {lsearch -stride 2 -start 1 {b 1 b 2} b} 0 -tcl 9.1
test {lsearch -stride of Tcl 9.1/7 8.6} {lsearch -stride 2 -bisect -inline {a 1 b 2 c 3} bb} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/7 9.1} {lsearch -stride 2 -bisect -inline {a 1 b 2 c 3} bb} {b 2} -tcl 9.1
test {lsearch -stride of Tcl 9.1/8 8.6} {lsearch -stride 3 {a 1 b 2} b} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/8 9.1} {lsearch -stride 3 {a 1 b 2} b} -error {list size must be a multiple of the stride length} -tcl 9.1
test {lsearch -stride of Tcl 9.1/9 8.6} {lsearch -stride 0 {a 1} b} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/9 9.1} {lsearch -stride 0 {a 1} b} -error {stride length must be at least 1} -tcl 9.1
test {lsearch -stride of Tcl 9.1/10 8.6} {lsearch -stride 2 -index 2 {a 1} b} -error {bad option "-stride": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} -tcl 8.6
test {lsearch -stride of Tcl 9.1/10 9.1} {lsearch -stride 2 -index 2 {a 1} b} -error {when used with "-stride", the leading "-index" value must be within the group} -tcl 9.1

test {info cmdtype gives the kind of a command in Tcl 9/1 8.6} {info cmdtype ::set} -error {unknown or ambiguous subcommand "cmdtype": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/1 9.1} {info cmdtype ::set} native -tcl 9.1 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/2 8.6} {proc p {} {}; info cmdtype p} -error {unknown or ambiguous subcommand "cmdtype": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/2 9.1} {proc p {} {}; info cmdtype p} proc -tcl 9.1 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/3 8.6} {interp alias {} al {} set; info cmdt al} -error {unknown or ambiguous subcommand "cmdt": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/3 9.1} {interp alias {} al {} set; info cmdt al} alias -tcl 9.1 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/4 8.6} {namespace eval e {proc x {} {}; namespace export x; namespace ensemble create}; namespace eval i {namespace import ::e::x}; list [info cmdtype e] [info cmdtype i::x]} -error {unknown or ambiguous subcommand "cmdtype": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/4 9.1} {namespace eval e {proc x {} {}; namespace export x; namespace ensemble create}; namespace eval i {namespace import ::e::x}; list [info cmdtype e] [info cmdtype i::x]} {ensemble import} -tcl 9.1 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/5 8.6} {oo::object create obj; list [info cmdtype obj] [info cmdtype [info object namespace obj]::my]} -error {unknown or ambiguous subcommand "cmdtype": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/5 9.1} {oo::object create obj; list [info cmdtype obj] [info cmdtype [info object namespace obj]::my]} {object privateObject} -tcl 9.1 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/6 8.6} {info cmdtype nosuch} -error {unknown or ambiguous subcommand "cmdtype": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/6 9.1} {info cmdtype nosuch} -error {unknown command "nosuch"} -tcl 9.1 -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/7 8.6} {expr {[info cmd] >= 0}} 1 -tcl 8.6 -limit none -allow interp
test {info cmdtype gives the kind of a command in Tcl 9/7 9.1} {expr {[info cmd] >= 0}} -error {unknown or ambiguous subcommand "cmd": must be args, body, class, cmdcount, cmdtype, commands, complete, constant, consts, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 9.1 -limit none -allow interp
# A target with no coroutines (macos-15-intel) has no `coroutine`.
test {info cmdtype gives the kind of a command in Tcl 9/8 8.6} {set c [interp create]; list [info cmdtype $c] [coroutine co eval yield; info cmdtype co]} -error {unknown or ambiguous subcommand "cmdtype": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} -tcl 8.6 -allow interp -needs coro
test {info cmdtype gives the kind of a command in Tcl 9/8 9.1} {set c [interp create]; list [info cmdtype $c] [coroutine co eval yield; info cmdtype co]} {interp coroutine} -tcl 9.1 -allow interp -needs coro

test {lsort accepts a unique prefix of an option, as in Tcl/1 8.6} {lsort -dict {b10 a2 b9}} {a2 b9 b10} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/1 9.1} {lsort -dict {b10 a2 b9}} {a2 b9 b10} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/2 8.6} {lsort -dict -decr {a2 a10 a1}} {a10 a2 a1} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/2 9.1} {lsort -dict -decr {a2 a10 a1}} {a10 a2 a1} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/3 8.6} {lsort -u -n {b B a b}} {a b} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/3 9.1} {lsort -u -n {b B a b}} {a b} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/4 8.6} {lsort -st 2 {b 1 a 2}} {a 2 b 1} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/4 9.1} {lsort -st 2 {b 1 a 2}} {a 2 b 1} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/5 8.6} {catch {lsort -in {b a}} m o; list $m [dict get $o -errorcode]} {{ambiguous option "-in": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique} {TCL LOOKUP INDEX option -in}} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/5 9.1} {catch {lsort -in {b a}} m o; list $m [dict get $o -errorcode]} {{ambiguous option "-in": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique} {TCL LOOKUP INDEX option -in}} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/6 8.6} {catch {lsort - {b a}} m; set m} {ambiguous option "-": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/6 9.1} {catch {lsort - {b a}} m; set m} {ambiguous option "-": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/7 8.6} {catch {lsort -x {b a}} m; set m} {bad option "-x": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/7 9.1} {catch {lsort -x {b a}} m; set m} {bad option "-x": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique} -tcl 9.1
test {lsort accepts a unique prefix of an option, as in Tcl/8 8.6} {catch {lsort -comm {b a}} m o; list $m [dict get $o -errorcode]} {{"-command" option must be followed by comparison command} {TCL ARGUMENT MISSING}} -tcl 8.6
test {lsort accepts a unique prefix of an option, as in Tcl/8 9.1} {catch {lsort -comm {b a}} m o; list $m [dict get $o -errorcode]} {{"-command" option must be followed by comparison command} {TCL ARGUMENT MISSING}} -tcl 9.1

test {rand and srand give the numbers of tclsh/1 8.6} {expr {srand(1)}} 7.826369259425611e-6 -tcl 8.6
test {rand and srand give the numbers of tclsh/1 9.1} {expr {srand(1)}} 7.826369259425611e-6 -tcl 9.1
test {rand and srand give the numbers of tclsh/2 8.6} {list [expr {srand(2)}] [expr {rand()}]} {1.5652738518851222e-5 0.2630755762863325} -tcl 8.6
test {rand and srand give the numbers of tclsh/2 9.1} {list [expr {srand(2)}] [expr {rand()}]} {1.5652738518851222e-5 0.2630755762863325} -tcl 9.1
test {rand and srand give the numbers of tclsh/3 8.6} {list [expr {srand(42)}] [expr {rand()}]} {0.00032870750889587566 0.5245871020129822} -tcl 8.6
test {rand and srand give the numbers of tclsh/3 9.1} {list [expr {srand(42)}] [expr {rand()}]} {0.00032870750889587566 0.5245871020129822} -tcl 9.1
test {rand and srand give the numbers of tclsh/4 8.6} {list [expr {srand(0)}] [expr {srand(2147483648)}] [expr {srand(123459876)}]} {0.24257829889775176 0.24257829889775176 0.24257829889775176} -tcl 8.6
test {rand and srand give the numbers of tclsh/4 9.1} {list [expr {srand(0)}] [expr {srand(2147483648)}] [expr {srand(123459876)}]} {0.24257829889775176 0.24257829889775176 0.24257829889775176} -tcl 9.1
test {rand and srand give the numbers of tclsh/5 8.6} {list [expr {srand(-1)}] [expr {srand(0xffffffff)}] [expr {srand(0x7fffffff)}]} {0.7574217011022483 0.7574217011022483 0.7574217011022483} -tcl 8.6
test {rand and srand give the numbers of tclsh/5 9.1} {list [expr {srand(-1)}] [expr {srand(0xffffffff)}] [expr {srand(0x7fffffff)}]} {0.7574217011022483 0.7574217011022483 0.7574217011022483} -tcl 9.1
test {rand and srand give the numbers of tclsh/6 8.6} {expr {srand(99999999999999999999)}} 0.370603699409684 -tcl 8.6
test {rand and srand give the numbers of tclsh/6 9.1} {expr {srand(99999999999999999999)}} 0.370603699409684 -tcl 9.1
test {rand and srand give the numbers of tclsh/7 8.6} {catch {expr {srand(1.5)}} m o; list $m [dict get $o -errorcode]} {{expected integer but got "1.5"} {TCL VALUE INTEGER}} -tcl 8.6
test {rand and srand give the numbers of tclsh/7 9.1} {catch {expr {srand(1.5)}} m o; list $m [dict get $o -errorcode]} {{} NONE} -tcl 9.1
test {rand and srand give the numbers of tclsh/8 8.6} {catch {expr {srand("x")}} m o; list $m [dict get $o -errorcode]} {{expected integer but got "x"} {TCL VALUE NUMBER}} -tcl 8.6
test {rand and srand give the numbers of tclsh/8 9.1} {catch {expr {srand("x")}} m o; list $m [dict get $o -errorcode]} {{} NONE} -tcl 9.1
test {rand and srand give the numbers of tclsh/9 8.6} {expr {srand(1)}; catch {expr {srand(1e10)}}; expr {rand()}} 0.13153778814316625 -tcl 8.6
test {rand and srand give the numbers of tclsh/9 9.1} {expr {srand(1)}; catch {expr {srand(1e10)}}; expr {rand()}} 0.13153778814316625 -tcl 9.1

test {interp set in Tcl 9.1} {apply {{} {set x foo; list [interp set {} x bar] $x [interp set {} x]}}} {bar bar bar} -tcl 9.1 -allow interp
test {interp set is absent in Tcl 8.6} {catch {interp set {} x}} 1 -tcl 8.6 -allow interp
test {child set in Tcl 9.1} {set i [interp create]; $i set v 7; set r [list [$i set v] [$i eval {set v}]]; interp delete $i; set r} {7 7} -tcl 9.1 -allow interp
test {load words the prefix in Tcl 9.1} {catch {load {} Unknown} m; set m} {no library with prefix "Unknown" is loaded statically} -tcl 9.1 -allow package
test {unload words the prefix in Tcl 9.1} {catch {unload {} Unknown} m; set m} {library with prefix "Unknown" is loaded statically and cannot be unloaded} -tcl 9.1 -allow package
test {load words the package in Tcl 8.6} {catch {load {} Unknown} m; set m} {package "Unknown" isn't loaded statically} -tcl 8.6 -allow package
test {interp limit time words in Tcl 9.1} {set i [interp create]; catch {interp limit $i time -seconds -1} m; interp delete $i; set m} {seconds must be non-negative} -tcl 9.1 -allow interp
test {opt package has version 0.4.10 in Tcl 9.1} {package require opt} 0.4.10 -tcl 9.1 -allow package
test {opt package has version 0.4.9 in Tcl 8.6} {package require opt} 0.4.9 -tcl 8.6 -allow package
test {msgcat mcn, mcutil, and mcpreferences with words} {namespace eval ::t1 {msgcat::mcset foo k v}; set l [msgcat::mclocale]; msgcat::mclocale foo; set r [list [msgcat::mcn ::t1 k] [msgcat::mcutil getpreferences DE_de] [msgcat::mcexists -namespace ::t1 k] [msgcat::mcpreferences x {}]]; msgcat::mclocale $l; set r} {v {de_de de {}} 1 {x {}}} -tcl 9.1 -allow clock,package
test {msgcat 1.7 words are absent in Tcl 8.6} {package require msgcat; list [catch {msgcat::mcpreferences x} m] $m [catch {msgcat::mcexists -namespace ::t1 k} m2] $m2 [catch {msgcat::mcn ::t1 k}] [info commands msgcat::mcutil] [lsearch -exact [namespace eval msgcat {namespace export}] mcn] [catch {msgcat::mcpackagelocale preferences x y}]} {1 {wrong # args: should be "msgcat::mcpreferences"} 1 {unknown option "-namespace"} 1 {} -1 1} -tcl 8.6 -allow clock,package

test {a bad number that is a list of one element with white space is a list in the message of Tcl 9} {
    set out {}
    foreach v [list "- +1.0" "{a b}" "a\\ b" "{a}" "{a}b c"] {
        lappend out [catch {format %g $v} m] $m
    }
    set out
} {1 {expected floating-point number but got a list} 1 {expected floating-point number but got a list} 1 {expected floating-point number but got a list} 1 {expected floating-point number but got "{a}"} 1 {expected floating-point number but got "{a}b c"}} -tcl 9.1

test {ldexp of zero is zero in Tcl 9.1} {expr {ldexp(0, 100)}} 0.0 -tcl 9.1
test {ldexp of zero is zero in Tcl 8.6} {expr {ldexp(0, 100)}} -error {invalid command name "tcl::mathfunc::ldexp"} -tcl 8.6
test {ldexp of zero still checks its second argument} {list [catch {expr {ldexp(0, "abc")}} m] $m [catch {expr {ldexp(0, 1.5)}} m] $m} {1 {expected integer but got "abc"} 1 {expected integer but got "1.5"}} -tcl 9.1
test {acosh below 1 is a domain error} {expr {acosh(-29152.656918928333)}} -error {domain error: argument not in valid range} -errorcode {ARITH DOMAIN {domain error: argument not in valid range}} -tcl 9.1
test {lgamma keeps its digits near the roots at 1 and 2} {list [expr {lgamma(1.0000000009241403)}] [expr {lgamma(1.25)}]} {-5.334282684674405e-10 -0.09827183642181316} -tcl 9.1
test {convertto utf-8 with replace writes U+FFFD for a surrogate (io-22)} {lmap s [list \ud800 a\ud800b\udc00c \u00e9\ud83dx\u20ac abc] {binary encode hex [encoding convertto -profile replace utf-8 $s]}} {efbfbd 61efbfbd62efbfbd63 c3a9efbfbd78e282ac 616263} -tcl 9.1 -allow channels
test {convertto utf-8 with tcl8 keeps a surrogate} {binary encode hex [encoding convertto -profile tcl8 utf-8 a\ud800b]} 61eda08062 -tcl 9.1 -allow channels
test {convertto -failindex utf-8 gives the start of the text (io-23)} {lmap s [list a\ud800 \u00e9\ud83dx \ud800 abc] {list [binary encode hex [encoding convertto -failindex i utf-8 $s]] $i}} {{61 1} {c3a9 2} {{} 0} {616263 -1}} -tcl 9.1 -allow channels
test {a byte with no character is the one of cp1252 with tcl8, also in a table (io-21)} {lmap e {shiftjis cp932 big5 euc-jp tis-620} {scan [encoding convertfrom -profile tcl8 $e \x80] %c}} {8364 8364 8364 8364 8364} -tcl 9.1 -allow channels
test {a byte with no character is its number in Tcl 8.6} {lmap e {shiftjis big5 euc-jp} {scan [encoding convertfrom $e \x80] %c}} {128 128 128} -tcl 8.6 -allow channels
test {CESU-8 takes no form that is too long, and no half with strict and replace (io-24)} {lmap b [list \xc1\xb7 \xe0\x80\x80 \xc0\x80 \xed\xa0\xbd \xed\xb8\x80a \xed\xa0\xbd\xed\xb8\x80] {
    set out {}
    foreach p {strict replace tcl8} {lappend out [encoding convertfrom -profile $p -failindex i cesu-8 $b] $i}
    lmap {t i} $out {list [binary encode hex [encoding convertto -profile tcl8 utf-8 $t]] $i}
}} {{{{} 0} {efbfbdefbfbd -1} {c381c2b7 -1}} {{{} 0} {efbfbdefbfbdefbfbd -1} {c3a0e282ace282ac -1}} {{{} 0} {efbfbd -1} {00 -1}} {{{} 3} {efbfbd -1} {eda0bd -1}} {{{} 0} {efbfbd61 -1} {edb88061 -1}} {{f09f9880 -1} {f09f9880 -1} {f09f9880 -1}}} -tcl 9.1 -allow channels
