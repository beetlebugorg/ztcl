# Tests of the string commands, regexp, and scan, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

# More digits than the shortest form has: the exact value (#211).
test {strings and format/1} {string length hello} 5
test {strings and format/2} {string index hello 1} e
test {strings and format/3} {string index hello end} o
test {strings and format/4} {string range hello 1 3} ell
test {strings and format/5} {string range hello 3 end} lo
test {strings and format/6} {string equal a a} 1
test {strings and format/7} {string equal -nocase A a} 1
test {strings and format/8} {string compare a b} -1
test {strings and format/9} {string compare b a} 1
test {strings and format/10} {string first l hello} 2
test {strings and format/11} {string last l hello} 3
test {strings and format/12} {string first z hello} -1
test {strings and format/13} {string map {a 1 b 2} abcab} 12c12
test {strings and format/14} {string map {abc 1 ab 2 a 3 {} z} xxabcabxaxyzab} xx12x3xyz2
test {strings and format/15} {string map -nocase {a b} AaAa} bbbb
test {strings and format/16} {string map {longkeyhere 1 e 2} {short e}} {short 2}
test {strings and format/17} {string tolower ABC} abc
test {strings and format/18} {string toupper abc} ABC
test {strings and format/19} {string trim {  a b  }} {a b}
test {strings and format/20} {string trimleft xxaxx x} axx
test {strings and format/21} {string trimright xxaxx x} xxa
test {strings and format/22} {string repeat ab 3} ababab
test {strings and format/23} {string is integer 12} 1
test {strings and format/24} {string is integer 1.2} 0
test {strings and format/25} {string is integer {}} 1
test {strings and format/26} {string is integer -strict {}} 0
test {strings and format/27} {string is double 1.5e3} 1
test {strings and format/28} {string is double abc} 0
test {strings and format/29} {string match a*c abc} 1
test {strings and format/30} {string match {a[0-9]} a5} 1
test {strings and format/31} {string match a?c ac} 0
test {strings and format/32} {string reverse abc} cba
test {strings and format/33} {string bogus} -error {unknown or ambiguous subcommand "bogus": must be bytelength, cat, compare, equal, first, index, is, last, length, map, match, range, repeat, replace, reverse, tolower, totitle, toupper, trim, trimleft, trimright, wordend, or wordstart}
test {strings and format/34} {format %d 42} 42
test {strings and format/35} {format %5d|%-5d| 42 42} {   42|42   |}
test {strings and format/36} {format %05d -42} -0042
test {strings and format/37} {format %+d 42} +42
test {strings and format/38} {format %x 255} ff
test {strings and format/39} {format %#X 255} 0XFF
test {strings and format/40} {format %o 8} 10
test {strings and format/41} {format %c 65} A
test {strings and format/42} {format %s%% a} a%
test {strings and format/43} {format %10s| a} {         a|}
test {strings and format/44} {format %.2s abcdef} ab
test {strings and format/45} {format %.2f 3.14159} 3.14
test {strings and format/46} {format %f 1} 1.000000
test {strings and format/47} {format %.2f 2.675} 2.67
test {strings and format/48} {format %.0f|%.0f|%.0f 0.5 1.5 2.5} 0|2|2
test {strings and format/49} {format %.1f|%.1f 0.25 0.35} 0.2|0.3
test {strings and format/50} {format %.2f|%.1f 9.995 9.95} 9.99|9.9
test {strings and format/51} {format %.0f|%.1f 9.5 0.95} 10|0.9
test {strings and format/52} {format %.2f 1.005} 1.00
test {strings and format/53} {format %.32e 0.1} 1.00000000000000005551115123125783e-01
test {strings and format/54} {format %.32e 2.1869999999999995e-4} 2.18699999999999949128193232894546e-04
test {strings and format/55} {format %.16e 0.1} 1.0000000000000001e-01
test {strings and format/56} {format %.20f 0.1} 0.10000000000000000555
test {strings and format/57} {format %.2f 1e23} 99999999999999991611392.00
test {strings and format/58} {format %.25g 0.1} 0.1000000000000000055511151
test {strings and format/59} {format %.25g 1e23} 99999999999999991611392
test {strings and format/60} {format %.20G 1e-5} 1.0000000000000000818E-05
test {strings and format/61} {format %.20f|%.20f 1e-30 0.5} 0.00000000000000000000|0.50000000000000000000
test {strings and format/62} {string length [format %.300f 1.0]} 302
test {strings and format/63} {format %8.3f| 2.5} {   2.500|}
test {strings and format/64} {format %e 12345.678} 1.234568e+04
test {strings and format/65} {format %g 0.0001} 0.0001
test {strings and format/66} {format %g 1234567} 1.23457e+06
test {strings and format/67} {format %g 100} 100
test {strings and format/68} {format %*d 4 7} {   7}
test {strings and format/69} {format %d a} -error {expected integer but got "a"}
test {strings and format/70} {format %d} -error {not enough arguments for all format specifiers}

# A sequence with zero repeats at the end of the input (an old underflow).
# The scan to the first candidate of a match.
# The lazy DFA: threads of more than one start, a character
# above 255, and a match after many cached steps.
# An empty match at the end of the text, and a start index at
# the end or after it, as in Tcl.
# A group in a lookahead has no capture and no number.
# A lookahead adds no text to the match.
# A search by halves gives the index of tclsh 9.1.0 also on a
# list out of order (ztcl#1642).
test {regexp, regsub, and the -regexp options/1} {regexp {a+b} xaaab} 1
test {regexp, regsub, and the -regexp options/2} {regexp {a.{0,5}b{0,3}} a} 1
test {regexp, regsub, and the -regexp options/3} {regexp {^a+b$} xaaab} 0
test {regexp, regsub, and the -regexp options/4} {regexp {(\d+)-(\d+)} {tel 555-1234 x} all a b; list $all $a $b} {555-1234 555 1234}
test {regexp, regsub, and the -regexp options/5} {regexp -inline {([a-z]+)(\d)?} abc} {abc abc {}}
test {regexp, regsub, and the -regexp options/6} {regexp -all -inline {\w+} {one two  three}} {one two three}
test {regexp, regsub, and the -regexp options/7} {regexp -all {a} banana} 3
test {regexp, regsub, and the -regexp options/8} {regexp -all -indices -inline {(fox|dog) \d} {a fox 1 b dog 2 fox}} {{2 6} {2 4} {10 14} {10 12}}
test {regexp, regsub, and the -regexp options/9} {regexp -inline -indices -nocase {B+} \u00e9\u00e9abbb} {{3 5}}
test {regexp, regsub, and the -regexp options/10} {regexp -inline -indices {\u65e5} xx\u00e9\u65e5} {{3 3}}
test {regexp, regsub, and the -regexp options/11} {regexp -inline -start 3 -indices {a*b} aabxab} {{4 5}}
test {regexp, regsub, and the -regexp options/12} {regexp -all -inline {[a-z]+ps} {the jumps cups x}} {jumps cups}
test {regexp, regsub, and the -regexp options/13} {regexp -indices {ab*c|bd} abbbbd m; set m} {4 5}
test {regexp, regsub, and the -regexp options/14} {regexp -inline -indices {x[ab]*y} xaxbby} {{2 5}}
test {regexp, regsub, and the -regexp options/15} {regexp -inline -indices {a[^ ]*s} "a\u00e9 b a\u00e9\u00e9s"} {{5 8}}
test {regexp, regsub, and the -regexp options/16} {regsub -all {o[^ ]*s} {foos boots so} <&>} {f<oos> b<oots> so}
test {regexp, regsub, and the -regexp options/17} {regexp -indices {an+} banana m; set m} {1 2}
test {regexp, regsub, and the -regexp options/18} {regexp -nocase {HELLO} {say hello}} 1
test {regexp, regsub, and the -regexp options/19} {regexp {a|ab} ab m; set m} ab
test {regexp, regsub, and the -regexp options/20} {regexp {x*?y} xxy m; set m} xxy
test {regexp, regsub, and the -regexp options/21} {regexp {a{2,3}} aaaa m; set m} aaa
test {regexp, regsub, and the -regexp options/22} {regexp {[[:digit:]]+} ab123 m; set m} 123
test {regexp, regsub, and the -regexp options/23} {regexp {(a)\1} xaa} 1
test {regexp, regsub, and the -regexp options/24} {regexp {\mfoo\M} {a foo b}} 1
test {regexp, regsub, and the -regexp options/25} {regexp {(a*)*b} aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaac} 0
test {regexp, regsub, and the -regexp options/26} {regexp {(} x} -error {couldn't compile regular expression pattern: parentheses () not balanced}
test {regexp, regsub, and the -regexp options/27} {regsub -all {a} banana A} bAnAnA
test {regexp, regsub, and the -regexp options/28} {regexp -start 2 {a*} {}} 1
test {regexp, regsub, and the -regexp options/29} {regexp -inline -indices -start 2 {a*} a} {{2 1}}
test {regexp, regsub, and the -regexp options/30} {regexp -nocase -start 1 {^.*$} "\n"} 1
test {regexp, regsub, and the -regexp options/31} {regsub -all {^.*$} "\n" <&>} {<
><>}
test {regexp, regsub, and the -regexp options/32} {regexp -all -inline -indices ^ "\na"} {{0 -1} {1 0}}
test {regexp, regsub, and the -regexp options/33} {regexp -start 1 ^ ab} 0
test {regexp, regsub, and the -regexp options/34} {regexp -start 2 ^ a} 0
test {regexp, regsub, and the -regexp options/35} {regsub -start 2 {a*} a <&>} a
test {regexp, regsub, and the -regexp options/36} {regexp -start 1 {\mb} ab} 1
test {regexp, regsub, and the -regexp options/37} {regexp -inline {(a)(?=(b))} ab} {a a}
test {regexp, regsub, and the -regexp options/38} {regexp -inline {(a)(?=(b)(c))(.)} abc} {ab a b}
test {regexp, regsub, and the -regexp options/39} {regexp -inline {(a)(?!(x))(b)} ab} {ab a b}
test {regexp, regsub, and the -regexp options/40} {regexp -inline {(?=(a(b)))(a)} ab} {a a} -ztcl {tclsh gives an empty match for the group in the lookahead}
test {regexp, regsub, and the -regexp options/41} {lindex [regexp -about {(a)(?=(b))}] 0} 1
test {regexp, regsub, and the -regexp options/42} {regsub {(a)(?=(b))} ab {[\1|\2]}} {[a|]b}
test {regexp, regsub, and the -regexp options/43} {catch {regexp {(a)(?=(b))\2} ab} m; string match {*invalid backreference number} $m} 1
test {regexp, regsub, and the -regexp options/44} {regexp -inline {x(?=a)} xa} x
test {regexp, regsub, and the -regexp options/45} {regexp -inline -indices {(?=a)} a} {{0 -1}}
test {regexp, regsub, and the -regexp options/46} {regexp -inline {x(?!a)} xaxb} x
test {regexp, regsub, and the -regexp options/47} {regexp -inline -indices {x(?!a)} xaxb} {{2 2}}
test {regexp, regsub, and the -regexp options/48} {regsub -all {\w+(?=,)} {a,b,c} <&>} <a>,<b>,c
test {regexp, regsub, and the -regexp options/49} {regexp -inline {(?=a(?=b))a} ab} a
test {regexp, regsub, and the -regexp options/50} {regsub {(\w+) (\w+)} {hello world} {\2 \1}} {world hello}
test {regexp, regsub, and the -regexp options/51} {regsub -all {\s+} {a  b   c} { } v; set v} {a b c}
test {regexp, regsub, and the -regexp options/52} {regsub -all {x*} abc -} -a-b-c-
test {regexp, regsub, and the -regexp options/53} {regsub -all {b} abc {[&]}} {a[b]c}
test {regexp, regsub, and the -regexp options/54} {switch -regexp abc {^x {list no} {b+} {list yes}}} yes
test {regexp, regsub, and the -regexp options/55} {switch -regexp -matchvar m abc {{a(b)c} {set m}}} {abc b}
test {regexp, regsub, and the -regexp options/56} {lsearch -regexp {foo bar baz} {^b}} 1
test {regexp, regsub, and the -regexp options/57} {lsearch -all -inline -regexp {foo bar baz} {^b}} {bar baz}
test {regexp, regsub, and the -regexp options/58} {lsearch -index 1 -exact {{a 1} {b 2}} 2} 1
test {regexp, regsub, and the -regexp options/59} {lsearch -start 2 {a b a b} a} 2
test {regexp, regsub, and the -regexp options/60} {lsearch -sorted -integer {1 3 5 7} 5} 2
test {regexp, regsub, and the -regexp options/61} {lsearch -bisect -integer {1 3 5 7} 4} 1
test {regexp, regsub, and the -regexp options/62} {set L {}; for {set i 0} {$i < 200} {incr i} {lappend L $i}; lsearch -sorted $L 100} -1
test {regexp, regsub, and the -regexp options/63} {lsearch -sorted -integer {1 1 1 2 2 2} 2} 3
test {regexp, regsub, and the -regexp options/64} {lsearch -bisect -integer {1 1 1 2 2 2} 1} 2
test {regexp, regsub, and the -regexp options/65} {lsearch -ascii -bisect {9 6 3 2 2 14 12 1 1 1} 14} -1
test {regexp, regsub, and the -regexp options/66} {lsearch -real -bisect -start 2 {2 7 8 14 9 2 4 5 1 9 8} 0} 1
test {regexp, regsub, and the -regexp options/67} {lsearch -dictionary -bisect {8 1 2 3 14 4 6 7 12 13 6} 8} 7
test {regexp, regsub, and the -regexp options/68} {lsearch -integer -sorted -decreasing -inline {9 7 5 3} 5} 5
test {regexp, regsub, and the -regexp options/69} {lsearch -bisect -start 5 {5} 2} -1
test {regexp, regsub, and the -regexp options/70} {lsearch -sorted -inline -start 9 {1 2} 2} {}
test {regexp, regsub, and the -regexp options/71} {lsearch -nocase -exact {A B} b} 1

test {a glob match has a bounded time/1} {string match {*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b} [string repeat a 4000]} 0 -notclsh {the match takes exponential time in tclsh}
test {a glob match has a bounded time/2} {string match {a*b*c} axxbyyc} 1
test {a glob match has a bounded time/3} {string match {a*b*c} axxbyy} 0
test {a glob match has a bounded time/4} {string match {*[0-9]?x} ab12x} 1
test {a glob match has a bounded time/5} {string match {a\*b} a*b} 1
test {a glob match has a bounded time/6} {string match -nocase {A*Z} abcz} 1
test {a glob match has a bounded time/7} {string match {} {}} 1
test {a glob match has a bounded time/8} {string match {*} {}} 1
test {a glob match has a bounded time/9} {string match {a*} b} 0

# An empty string: only a negative first index with a last index
# of 0 or more inserts the text (ztcl#1236).
test {string commands count characters/1} {string length caf\u00e9} 4
test {string commands count characters/2} {string length \u65e5\u672c\u8a9e} 3
test {string commands count characters/3} {string index \u65e5\u672c\u8a9e 1} 本
test {string commands count characters/4} {string index \u65e5\u672c\u8a9e end} 語
test {string commands count characters/5} {string range a\u00e9b\u00e9c 1 3} ébé
test {string commands count characters/6} {string reverse a\u00e9b} béa
test {string commands count characters/7} {string first b \u00e9\u00e9b} 2
test {string commands count characters/8} {string last b \u00e9b\u00e9b} 3
test {string commands count characters/9} {string replace \u00e9\u00e9\u00e9 1 1 x} éxé
test {string commands count characters/10} {list [string replace {} 0 0 A] [string replace {} -1 0 A] [string replace {} -5 3 A] [string replace {} 0 -1 A] [string replace {} -1 end A] [string replace abc 3 3 A]} {{} A A {} {} abc}
test {string commands count characters/11} {string first b \u00e9b\u00e9b 2} 3
test {string commands count characters/12} {string length abc} 3

# A long string with one non-ASCII character, read two times.
# An append that grows the buffer in place gives a new length.
# A prefix of a counted string has its own count.
test {the count cache of long strings stays true/1} {set s [string repeat abcd 100]\u00e9; list [string length $s] [string index $s end] [string length $s] [string index $s 399]} {401 é 401 d}
test {the count cache of long strings stays true/2} {set s [string repeat x 300]; set n [string length $s]; append s \u00e9\u00e9; list $n [string length $s] [string index $s 301]} {300 302 é}
test {the count cache of long strings stays true/3} {set a [string repeat ab 200]; string length $a; set a [string range $a 0 397]\u00e9; list [string length $a] [string bytelength $a]} {399 400}

test scan/1 {scan {12 abc 3.5} {%d %s %f} a b c; list $a $b $c} {12 abc 3.5}
test scan/2 {scan {12 abc 3.5} {%d %s %f}} {12 abc 3.5}
test scan/3 {scan ff %x} 255
test scan/4 {scan 0x1A %i} 26
test scan/5 {scan A %c} 65
test scan/6 {scan \uDCDC %c} 56540
test scan/7 {scan [format %c 0xD800] %c} 55296
test scan/8 {scan \uD83D\uDE02 %c} 128514
test scan/9 {string length \uD83Dx} 2
test scan/10 {string toupper \U10428} 𐐀 -ztcl {tclsh 8.6 has no character above U+FFFF}
test scan/11 {scan {} a%d x} -1
test scan/12 {scan + %i x} -1
test scan/13 {scan 0x %i%s} {0 x}
test scan/14 {scan {0b10 0b101} {%i%s %b}} {0 b10 5}
test scan/15 {scan 99999999999999999999 %d} 9223372036854775807
test scan/16 {scan 1ffffffffffffffff %llx} 36893488147419103231
test scan/17 {scan -1 %u} 18446744073709551615
test scan/18 {scan 5 %llu} -error {unsigned bignum scans are invalid}
test scan/19 {scan -Inf %g} -Inf
test scan/20 {scan abc {bogus%1$c%5$c}} {{} {} {} {} {}}
test scan/21 {scan {x=42;} {x=%d;} v; set v} 42
test scan/22 {scan abc123 {%[a-z]%d} w n; list $w $n} {abc 123}
test scan/23 {scan 12345 %2d%3d a b; list $a $b} {12 345}
test scan/24 {scan {} %d v} -1
test scan/25 {scan abc %d v} 0
test scan/26 {scan {1 2} {%*d %d}} 2
test scan/27 {scan -7 %d} -7
test scan/28 {scan 1 {%d %d} a} -error {different numbers of variable names and field specifiers}

# The lines of tclsh 8.6.16: the default, the form of Windows, and
# two classes that share characters.
test {the word commands read tcl_wordchars and tcl_nonwordchars, as tclsh (ztcl#979)} "proc all {} {
    list \[tcl_endOfWord \"a-b c\" 0\] \[tcl_startOfNextWord \"a-b c\" 2\] \[tcl_startOfPreviousWord \"a-b c d\" 5\] \\
        \[tcl_endOfWord \"buy milk.\" 3\] \[tcl_endOfWord \"buy milk\" 3\] \[tcl_wordBreakAfter \"a-b c\" 2\]
}
set r \[list \[all\]\]
set tcl_wordchars {\\S}; set tcl_nonwordchars {\\s}
lappend r \[all\]
set tcl_nonwordchars {\\W}
lappend r \[list \[tcl_endOfWord \"1!a_b-,\" 0\] \[tcl_startOfNextWord \"1!a_b-,\" 0\] \[tcl_startOfPreviousWord \"1!a_b-,\" 3\] \[tcl_endOfWord \"buy milk.\" 3\] \[tcl_endOfWord \"buy milk\" 3\] \[tcl_wordBreakAfter \"a-b c\" 2\]\]" {{1 4 4 8 -1 3} {3 4 4 -1 -1 3} {6 6 0 8 -1 3}}
test {regexp/244 Tcl 8.6 rules of the parser of patterns} {lmap {re s} {{a(?#comment)b} ab {a[[.zero.]]} a0 {a\701b} a81b {(?x)ab{ 1 , 2 }c} abc {***:\w+} ab {a\x41a} aAa} {regexp -inline -- $re $s}} {ab a0 a81b abc ab aAa} -tcl 8.6
test {regexp/244 the errors of ranges and directors} {lmap re {{a[0-[=x=]]} {a[0-[:digit:]]} {a[a-b-c]} ***? ***x {(?x){ 1 }}} {catch {regexp -- $re a} m; set m}} {{couldn't compile regular expression pattern: invalid character range} {couldn't compile regular expression pattern: invalid character range} {couldn't compile regular expression pattern: invalid character range} {couldn't compile regular expression pattern: invalid regexp (reg version 0.8)} {couldn't compile regular expression pattern: quantifier operand invalid} {couldn't compile regular expression pattern: quantifier operand invalid}} -tcl 8.6
test {regsub/244 an empty pattern with -all} {list [regsub -all "" foo bar s1] $s1 [regsub -all "" "" bar s2] $s2} {3 barfbarobaro 0 {}}
test {regexp/1856 a group with a quantified (?:...) keeps its text} {lmap {re s} {{^((?:=)+)\s*(.+?)\s*(?:=)+$} {== AB ==} {^((?:ab)+)(x)(?:ab)+$} ababxab {^(a(?:b)*)c(?:b)*$} abbcb} {regexp -inline -- $re $s}} {{{== AB ==} == AB} {ababxab abab x} {abbcb abb}}
test {string is/1879 the classes follow the Unicode category} {lmap c {\U1F510 \U1D400 ٣ \U1D7CE $ + _ ‿ ­  } {list [string is alpha $c] [string is digit $c] [string is punct $c] [string is wordchar $c] [string is control $c] [string is print $c]}} {{0 0 0 0 0 1} {1 0 0 1 0 1} {0 1 0 1 0 1} {0 1 0 1 0 1} {0 0 0 0 0 1} {0 0 0 0 0 1} {0 0 1 1 0 1} {0 0 1 1 0 1} {0 0 0 0 1 0} {0 0 0 0 0 1}} -ztcl {tclsh 8.6 has no character above U+FFFF}
test {regexp/1879 [[:alpha:]] and \w take no symbol outside the BMP} {list [regexp {^[[:alpha:]]$} \U1F510] [regexp {^\w$} \U1F510] [regexp {^\w$} \U1D400]} {0 0 1} -ztcl {tclsh 8.6 has no character above U+FFFF}
test {regexp/2599 a group of an alternative that did not match is unset} {list [regexp -inline {(a|b)*|.*} abc] [regexp -inline {(?:(a)*|ac)d} acd] [regexp -inline {(?:(a)|(b)|c)+} abc]} {{abc {}} {acd {}} {abc {} {}}}
test {regexp/2599 the last pass of a quantifier with a minimum of 1} {lmap {re s} {{(a+)+} aa {(.*)+} a {(a|b|ab)+} abab {(a+?){2}$} aaaa {(a+){2,3}?} aaaa {((a|b)+c?){2,}} abcab {(a+)+\1b} aaab} {regexp -inline -indices -- $re $s}} {{{0 1} {1 1}} {{0 0} {1 0}} {{0 3} {3 3}} {{0 3} {1 3}} {{0 1} {1 1}} {{0 4} {4 4} {4 4}} {{0 3} {1 1}}}
test {regexp/2599 a back reference with no match takes no cubic time} {lmap re {{(\w+)\s+\1} {(\w+) \1} {(.)(.)\2\1} {\m(\w+)\s+\1\M}} {regexp $re [string repeat {abc def } 500]}} {0 0 0 0} -limit 100000
test {regexp/2599 a back reference after a long text} {list [regexp {<(\w+)>.*</\1>} "<a>[string repeat <b>x</c> 100]"] [regexp {(['"]).*\1} '[string repeat abcdefgh 500]'] [regexp {^(.*)x\1y} [string repeat ax 300]]} {0 1 0} -limit 200000
test {regexp/2599 the ends of a match with a back reference} {lmap {re s} {{(a*)\1b} aaab {(a+?)\1+?c} aaaac {(.+)\1} xabcabcab {(a*)(b*)\1x} aabbaax {(a|ab)(c|bcd)?\1} abcdab {(?i)(ab)\1} abAB {(a)\1{0}b} ab {(\w)\1(?=c)} aabbc} {regexp -inline -- $re $s}} {{aab a} {aaaac a} {abcabc abc} {aabbaax aa bb} {abcda a bcd} {abAB ab} {ab a} {bb b}}
test {regexp/2599 the compute limit stops a pattern with back references} {regexp {^(a*)(a*)(a*)(a*)(a*)x\5\4\3\2\1y$} [string repeat a 200]x[string repeat a 201]y} -error {compute limit reached} -limit 100000 -notclsh {a compute limit}
test {regexp -about/2599 a back reference that cannot match the empty text} {list [regexp -about {(a)\1}] [regexp -about {(a*)\1}]} {{1 {REG_UBACKREF REG_UNONPOSIX}} {1 {REG_UBACKREF REG_UNONPOSIX REG_UEMPTYMATCH}}}
test {regexp/2599 a group with the count 0 is unset} {list [regexp -inline -indices {x(){0}y} xy] [regexp -inline -indices {x(a*){0,0}y} xy]} {{{0 1} {-1 -1}} {{0 1} {-1 -1}}}
test {regexp -nocase/2599 [:upper:] and [:lower:] take each letter and digit} {list [regexp -nocase {[[:upper:]]} 1] [regexp -nocase {[^[:lower:]]} 5] [regexp {(?i)^[[:lower:]]+$} aB3] [regexp {[[:upper:]]} 1] [regexp -nocase {[[:upper:]]} _]} {1 0 1 0 0}
test {regexp -nocase/2599 the title form and the long uppercase form} {list [regexp -nocase \u01c4 \u01c5] [regexp -nocase {[\u01c5]} \u01c4] [regexp -nocase \u00df \u1e9e] [regexp -nocase \u0250 \u2c6f] [regexp -nocase \u023a \u2c65] [regexp -nocase {^[\u01c4-\u01c6]+$} \u01c4\u01c5\u01c6]} {1 1 1 1 1 1}
test {regexp -nocase/2599 the case forms are those of the character of the pattern} {list [regexp -nocase {[\u212a]} k] [regexp -nocase {[j-l]} \u212a] [regexp -nocase {^[^a-c]$} B] [regexp -nocase {^[\u0430-\u044f]+$} \u0416\u0436]} {1 0 0 1}
test {regexp/2599 \x reads one or two digits} {list [regexp -inline {\x61c} ac] [regexp -inline {[\x613]+} a3] [regexp -inline {\x9} \t] [regexp {\x0061} a]} [list ac a3 [list \t] 0] -tcl 9.1
test {regexp/2599 \x reads one or two digits, at 8.6} {list [regexp -inline {\x61c} ac] [regexp {\x0061} a]} {ac 0} -tcl 8.6
test {switch -regexp/2599 -indexvar counts characters} {switch -regexp -matchvar m -indexvar i -- x\u00e9ab {{(a)(b)(c)?} {list $m $i}}} {{ab a b {}} {{2 3} {2 2} {3 3} {-1 -1}}}
test {regexp/2599 an empty branch of an ERE} {list [regexp {(?e)a|} x] [regexp {(?e)()} x] [regexp {(?e)} x] [regexp -inline {(?e)(a|)b} b] [regexp -about {(?e)a|}]} {1 1 1 {b {}} {0 {REG_UNONPOSIX REG_UUNSPEC REG_UEMPTYMATCH}}}
test {regexp/2599 a bound of a BRE with no first number} {list [regexp -inline {(?b)a\{,2\}} aaa] [regexp -inline {(?b)a\{,\}} aaa] [regexp -inline {(?b)a\{\}b} ab] [catch {regexp {(?b)a\{x\}} a} m] [regsub {.*: } $m {}] [catch {regexp {(?b)a\{} a} m] [regsub {.*: } $m {}]} {aa aaa b 1 {invalid repetition count(s)} 1 {braces {} not balanced}}
test {regexp/2599 the class [:ascii:]} {list [regexp -inline {[[:ascii:]]+} abc\u00e9] [regexp -inline {[^[:ascii:]]+} abc\u00e9]} "abc \u00e9"
test {regexp/2599 the back references that Tcl refuses} {lmap re {{(a){0}b\1} {((a){0}b)\2} {(a)(?=\1)} {(a)(?!(b)\1)}} {catch {regexp $re b} m; regsub {.*: } $m {}}} [lrepeat 4 {invalid backreference number}]
test {regexp/2599 a class starts no range} {lmap re {{[\d-z]} {[a-\d]} {[[:digit:]-z]} {[\d-\d]} {[\D]}} {catch {regexp -- $re -} m; regsub {.*: } $m {}}} {{invalid character range} {invalid character range} {invalid character range} {invalid character range} {invalid escape \ sequence}}
test {regexp/2599 a - after a class at the end of a bracket} {list [regexp {[\d-]} -] [regexp {[[:digit:]-]} -]} {1 1}
test {regexp/2599 a backslash before a letter that is not ASCII} {lmap re {\\\u00e9 \[\\\u00e9\] \\\u0663} {catch {regexp $re x} m; regsub {.*: } $m {}}} [lrepeat 3 {invalid escape \ sequence}]
test {regexp/2599 a backslash before another character that is not ASCII} {list [regexp \\\u20ac \u20ac] [regexp (?e)\\\u00e9 \u00e9]} {1 1}
test {regexp/2599 the options need their whole name} {list [catch {regexp -indice A a} m] [string range $m 0 9] [catch {regsub -al A a x} m] [string range $m 0 9] [catch {regsub -noc A a x} m] [string range $m 0 9] [regexp -noc A a]} {1 {bad option} 1 {bad option} 1 {bad option} 1}
test {regexp/2599 the classes [:blank:] and [:print:] outside ASCII} {list [regexp {[[:blank:]]} \u00a0\u2003\u3000] [regexp {^[[:blank:]]+$} "\t "] [regexp {^[[:print:]]+$} \u200b\u0085\u00a0] [regexp {[[:print:]]} \t\n]} {0 1 1 0}
test {regexp/2599 the preference of a bound with two numbers} {list [regexp -inline {(?:a+){1,1}?b+?} abbb] [regexp -inline {(?:a+?){2,2}b+} aabbb] [regexp -inline {(?:a+){1}?b+?} abbb] [regexp -inline {(?:a+?){1}b+} abbb]} {ab aabbb abbb ab}
test {regexp/2599 the body of a quantifier gives the length of each pass} {list [regexp -inline {^(a+)*?$} aaa] [regexp -inline {^(a+?)*$} aaa] [regexp -inline {x|(a|b|bb)*?c} abbc]} {{aaa aaa} {aaa a} {abbc bb}}
test {regexp -nocase/2599 a back reference to a letter with a longer lowercase form} {lmap {a b} {\u023a \u2c65 \u2c65 \u023a \u023e \u2c66 \u01c4 \u01c5 k \u212a \u03c3 \u03c2} {regexp -nocase ($a)\\1 $a$b}} {1 1 1 1 0 0}
test {regexp -nocase/2599 the compute limit stops the compile of large ranges} {regexp -nocase [string repeat "\[\u0100-\U10FFFF\]" 2000] x} -error {compute limit reached} -limit 40000 -notclsh {a compute limit}
test {regexp/2599 the compute limit stops the compile of large bounds} {regexp [string repeat {(?:[a]?){255}} 60] b} -error {compute limit reached} -limit 5000 -notclsh {a compute limit}
test {regexp/2599 bounds of the empty text in each other} {regexp {(?:(?:(?:(?:(?:){255}){255}){255}){255}){255}a} a} 1 -limit 5000 -notclsh {tclsh refuses the pattern: too complex}
test {regexp/2599 back references to empty groups in each other} {set p (); for {set i 1} {$i < 60} {incr i} {append p "(\\$i\\$i)"}; regexp $p a} 1 -limit 50000 -notclsh {tclsh refuses the pattern: out of memory}
test {regexp -nocase/2599 a range of many characters} {list [regexp -nocase {[\u0100-\U10FFFF]} \u00ff] [regexp -nocase {[\u0100-\U10FFFF]} y] [regexp -nocase {[\u0100-\U10FFFF]} \u4e00] [regexp -nocase {[\x3e-\x81]+} "=>a\x7f\x81\x82"]} {1 0 1 1}
test {a back reference to a group with no match never matches (re-17) 8.6} {list [regexp {(?:(a)|b)\1} b] [regexp {(?:(a)|b)\1} aa] [regexp {^(a)?\1$} {}]} {0 1 0} -tcl 8.6
test {a back reference to a group with no match never matches (re-17) 9.1} {list [regexp {(?:(a)|b)\1} b] [regexp {(?:(a)|b)\1} aa] [regexp {^(a)?\1$} {}]} {0 1 0} -tcl 9.1
test {regexp takes a prefix of -nocase (re-42) 8.6} {set c regexp; list [catch {$c -noc A a}] [regexp -noc A a] [catch {regexp -no A a} m] $m} {1 1 0 1} -tcl 8.6
test {regexp takes a prefix of -nocase (re-42) 9.1} {set c regexp; list [catch {$c -noc A a}] [regexp -noc A a] [catch {regexp -no A a} m] $m} {1 1 0 1} -tcl 9.1
