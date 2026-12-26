# Tests of binary and byte arrays, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {lset, lsort options, and binary/1} {set l {a b c}; lset l 1 x} {a x c}
test {lset, lsort options, and binary/2} {set l {a {b c} d}; lset l 1 0 x} {a {x c} d}
test {lset, lsort options, and binary/3} {set l {a {b c} d}; lset l {1 end} x} {a {b x} d}
test {lset, lsort options, and binary/4} {set l {a b}; lset l 2 c} {a b c}
test {lset, lsort options, and binary/5} {set l {a b}; lset l 5 c} -error {list index out of range}
test {lset, lsort options, and binary/6} {set l {a b}; lset l z} z
test {lset, lsort options, and binary/7} {lsort -stride 2 {b 2 a 1 c 3}} {a 1 b 2 c 3}
test {lset, lsort options, and binary/8} {lsort -stride 2 -index 1 -integer {b 20 a 100 c 3}} {c 3 b 20 a 100}
test {lset, lsort options, and binary/9} {lsort -stride 2 -indices {b 2 a 1 c 3}} {2 3 0 1 4 5}
test {lset, lsort options, and binary/10} {lsort -stride 2 -indices -index 1 -integer {a 2 b 1 c 2}} {2 3 0 1 4 5}
test {lset, lsort options, and binary/11} {lsort -real {1.0 NaN 0.0}} -error {floating point value is Not a Number}
test {lset, lsort options, and binary/12} {lsort -real {NaN}} -error {floating point value is Not a Number}
test {lset, lsort options, and binary/13} {lsort -nocase -ascii {a2 y -2 1.5 B A}} {-2 1.5 A a2 B y}
test {lset, lsort options, and binary/14} {lsort -index {0 1} {{{a 2}} {{b 1}}}} {{{b 1}} {{a 2}}}
test {lset, lsort options, and binary/15} {lsort -command {apply {{a b} {expr {$a - $b}}}} {3 1 2}} {1 2 3}
test {lset, lsort options, and binary/16} {lsort -dictionary {a10 a2 A3 a1}} {a1 a2 A3 a10}
test {lset, lsort options, and binary/17} {lsort -indices {c a b}} {1 2 0}
test {lset, lsort options, and binary/18} {binary scan [binary format i 258] c* b; set b} {2 1 0 0}
test {lset, lsort options, and binary/19} {binary scan [binary format d 1.5] d x; set x} 1.5
test {lset, lsort options, and binary/20} {binary scan \xff\x01 cuc a b; list $a $b} {255 1}
test {lset, lsort options, and binary/21} {binary scan [binary format a3S ab 513] a3H4 s h; list $s $h} "ab\u0000 0201"
test {lset, lsort options, and binary/22} {string length [binary format w 1]} 8

test {byte arrays: the string form, the compares, and the string commands/1} {set b [binary format c* {0 65 200 255}]; string length $b} 4
test {byte arrays: the string form, the compares, and the string commands/2} {set b [binary format c* {65 200}]; string bytelength $b} 3
test {byte arrays: the string form, the compares, and the string commands/3} {set b [binary format c* {65 200}]; expr {$b eq "A\u00c8"}} 1
test {byte arrays: the string form, the compares, and the string commands/4} {set b [binary format c* {65 200}]; string equal $b A\u00c8} 1
test {byte arrays: the string form, the compares, and the string commands/5} {set b [binary format c* {65 200}]; string compare $b [binary format c* {65 201}]} -1
test {byte arrays: the string form, the compares, and the string commands/6} {set b [binary format c* {200 65}]; string compare -length 1 $b [binary format c* {200 66}]} 0
test {byte arrays: the string form, the compares, and the string commands/7} {set b [binary format c* {200 65 66}]; scan [string index $b 0] %c} 200
test {byte arrays: the string form, the compares, and the string commands/8} {set b [binary format c* {200 65 66}]; string range $b 1 end} AB
test {byte arrays: the string form, the compares, and the string commands/9} {set b [binary format c* {200 65}]; scan [string range $b 0 0] %c} 200
test {byte arrays: the string form, the compares, and the string commands/10} {set b [binary format c* {200 65}]; string length [string repeat $b 3]} 6
test {byte arrays: the string form, the compares, and the string commands/11} {set b [binary format c* {200 65}]; string length [string cat $b $b]} 4
test {byte arrays: the string form, the compares, and the string commands/12} {set b [binary format c 200]; append b \u4e00; list [string length $b] [scan [string index $b 1] %c]} {2 19968}
test {byte arrays: the string form, the compares, and the string commands/13} {set b [binary format a* {a b c}]; lindex $b 1} b
test {byte arrays: the string form, the compares, and the string commands/14} {set b [binary format a* 42]; expr {$b + 1}} 43
test {byte arrays: the string form, the compares, and the string commands/15} {set b [binary format c* {200}]; dict set d $b 1; dict get $d \u00c8} 1
test {byte arrays: the string form, the compares, and the string commands/16} {binary encode base64 [binary decode base64 AP8=]} AP8=
test {byte arrays: the string form, the compares, and the string commands/17} {string length [binary encode base64 [binary format x300]]} 400
test {byte arrays: the string form, the compares, and the string commands/18} {set e [binary encode base64 -maxlen 4 -wrapchar \u00e9 abcdef]; string length $e} 9
test {byte arrays: the string form, the compares, and the string commands/19} {binary scan [binary decode hex 41c8] a* x; scan [string index $x 1] %c} 200
test {byte arrays: the string form, the compares, and the string commands/20} {set b {}; for {set i 0} {$i < 300} {incr i} {append b [binary format s $i]}; binary scan $b s* l; list [string length $b] [lindex $l end]} {600 299}
test {byte arrays: the string form, the compares, and the string commands/21} {set b [binary format c 200]; append b [binary format c 65] [binary format c 201]; binary encode hex $b} c841c9
test {byte arrays: the string form, the compares, and the string commands/22} {set b [binary format c 200]; append b x; binary encode hex $b} c878

# As Tcl (binary-37.10 to 37.13): the field gets no variable, and
# binary format keeps its limit, since it makes the bytes.
test {binary scan takes a count past the end of the value/1} {binary scan x a2147483647 r} 0
test {binary scan takes a count past the end of the value/2} {binary scan x a4294967296 r} 0
test {binary scan takes a count past the end of the value/3} {binary scan x a18446744073709551616 r} 0
test {binary scan takes a count past the end of the value/4} {binary scan abcdefgh c100000000 r} 0
test {binary scan takes a count past the end of the value/5} {binary scan ab a1a99999999999 p q; set p} a
test {binary scan takes a count past the end of the value/6} {binary format a99999999999 x} -error {the count of a binary field is too large} -ztcl {tclsh gives the bytes up to the end of the value}

# With no -strict, a character outside the alphabet is skipped,
# and padding ends the data, as in Tcl.
test {more dict subcommands and binary encode/1} {dict remove {a 1 b 2 c 3} b z} {a 1 c 3}
test {more dict subcommands and binary encode/2} {dict replace {a 1 b 2} b 5 c 6} {a 1 b 5 c 6}
test {more dict subcommands and binary encode/3} {dict map {k v} {a 1 b 2} {expr {$v * 10}}} {a 10 b 20}
test {more dict subcommands and binary encode/4} {dict filter {a 1 b 2 ab 3} key a*} {a 1 ab 3}
test {more dict subcommands and binary encode/5} {dict filter {a 1 b 2 c 1} value 1} {a 1 c 1}
test {more dict subcommands and binary encode/6} {dict filter {a 1 b 2 c 3} script {k v} {expr {$v > 1}}} {b 2 c 3}
test {more dict subcommands and binary encode/7} {set d {a 1 b 2}; dict update d a x b y {incr x 10; unset y}; set d} {a 11}
test {more dict subcommands and binary encode/8} {set d {a 1 b 2}; dict with d {incr a; set b 9}; set d} {a 2 b 9}
test {more dict subcommands and binary encode/9} {set d {p {a 1}}; dict with d p {incr a 4}; set d} {p {a 5}}
test {more dict subcommands and binary encode/10} {binary encode hex abc} 616263
test {more dict subcommands and binary encode/11} {binary decode hex 616263} abc
test {more dict subcommands and binary encode/12} {binary encode base64 {hello world}} aGVsbG8gd29ybGQ=
test {more dict subcommands and binary encode/13} {binary decode base64 aGVsbG8gd29ybGQ=} {hello world}
test {more dict subcommands and binary encode/14} {binary decode base64 !YWJj} abc
test {more dict subcommands and binary encode/15} {binary decode base64 \x80YWJj} abc
test {more dict subcommands and binary encode/16} {binary decode base64 YQ===} a
test {more dict subcommands and binary encode/17} {binary decode base64 YWJjY=FiYw==} abc
test {more dict subcommands and binary encode/18} {binary decode base64 =Q} "\u0001"
test {more dict subcommands and binary encode/19} {catch {binary decode base64 -strict =YWJj} m; set m} {invalid base64 character "=" at position 0}
test {more dict subcommands and binary encode/20} {catch {binary decode base64 -strict YQ==YQ} m; set m} {invalid base64 character "=" at position 3}
test {more dict subcommands and binary encode/21} {binary decode hex -strict 414} A
test {more dict subcommands and binary encode/22} {catch {binary decode hex {4 !}} m; set m} {invalid hexadecimal digit "!" at position 2}
test {more dict subcommands and binary encode/23} {binary encode base64 -maxlen 4 abcdef} {YWJj
ZGVm}
test {more dict subcommands and binary encode/24} {binary decode hex 6g} -error {invalid hexadecimal digit "g" at position 1}

# As Tcl (binary-2.8, 16.*, 17.3): a field after X or @ writes over
# the bytes there and keeps the bytes after it.
test {binary format writes at a cursor that X and @ move back/1} {binary encode hex [binary format a*X3a2 foobar x]} 666f6f780072
test {binary format writes at a cursor that X and @ move back/2} {binary format A*X3A2 foobar x} {foox r}
test {binary format writes at a cursor that X and @ move back/3} {binary format a*X*a foo z} zoo
test {binary format writes at a cursor that X and @ move back/4} {binary format a*X3a foobar z} foozar
test {binary format writes at a cursor that X and @ move back/5} {binary format {a*  @0  a2 @* a*} foobar ab blat} abobarblat
test {binary format writes at a cursor that X and @ move back/6} {binary encode hex [binary format a3@5a1 abc d]} 616263000064

# Tcl skips more padding with no -strict.
test {binary encode and decode base64/1} {binary encode base64 {}} {}
test {binary encode and decode base64/2} {binary encode base64 a} YQ==
test {binary encode and decode base64/3} {binary encode base64 ab} YWI=
test {binary encode and decode base64/4} {binary encode base64 abc} YWJj
test {binary encode and decode base64/5} {binary encode base64 abcd} YWJjZA==
test {binary encode and decode base64/6} {binary decode base64 YQ==} a
test {binary encode and decode base64/7} {binary decode base64 YWI=} ab
test {binary encode and decode base64/8} {binary decode base64 YWJj} abc
test {binary encode and decode base64/9} {binary decode base64 "YWJj\nZA=="} abcd
test {binary encode and decode base64/10} {binary decode base64 YWJj====} abc
test {binary encode and decode base64/11} {binary decode base64 -strict "YWJj ZA=="} -error {invalid base64 character " " at position 4}
test {binary encode and decode base64/12} {binary decode base64 YQ==Y} a
test {binary encode and decode base64/13} {binary decode base64 "Y!Q="} a
test {binary encode and decode base64/14} {binary encode base64 -maxlen 4 -wrapchar | abcdefgh} YWJj|ZGVm|Z2g=
test {binary encode and decode base64/15} {string length [binary decode base64 [binary encode base64 [string repeat ab 1000]]]} 2000
test {binary encode and decode base64/16} {binary encode base64 "\u00e9\u00ff"} 6f8=
test {binary encode and decode base64/17} {string length [binary decode base64 6f8=]} 2
test {binary encode and decode base64/18} {binary encode hex abc} 616263

# As Tcl (binary-1.3, 19.1).
test {binary takes a unique prefix of a subcommand/1} {binary f} -error {wrong # args: should be "binary format formatString ?arg ...?"}
test {binary takes a unique prefix of a subcommand/2} {binary s} -error {wrong # args: should be "binary scan value formatString ?varName ...?"}
test {binary takes a unique prefix of a subcommand/3} {binary e hex ab} 6162
test {binary takes a unique prefix of a subcommand/4} {binary fo a2 x} "x\u0000"
test {binary takes a unique prefix of a subcommand/5} {binary x} -error {unknown or ambiguous subcommand "x": must be decode, encode, format, or scan}
test {binary takes a unique prefix of a subcommand/6} {binary {}} -error {unknown or ambiguous subcommand "": must be decode, encode, format, or scan}

# A NaN with a payload shows it in hex with no quiet bit (binary-64.2).
test {a NaN shows its payload} {lmap w {0x7ff0123456789aBc 0xfff0000000000001 0x7ff8000000000000 0xfff8000000000000 0x7ff8000000000001} {binary scan [binary format w $w] q d; set d}} {NaN(123456789abc) -NaN(1) NaN -NaN NaN(1)}

# Tcl counts the arguments before it reads an option: encode takes
# option/value pairs before one data argument, so its count is odd, and
# decode takes one flag at most before the data.
test {binary counts its arguments before the options/1} {binary encode base64 -foo bar} -error {wrong # args: should be "binary encode base64 ?-maxlen len? ?-wrapchar char? data"}
test {binary counts its arguments before the options/2} {binary encode base64 -foo bar x} -error {bad option "-foo": must be -maxlen or -wrapchar}
test {binary counts its arguments before the options/3} {binary encode base64 -maxlen} LW1heGxlbg==
test {binary counts its arguments before the options/4} {binary encode base64 -maxlen 76} -error {wrong # args: should be "binary encode base64 ?-maxlen len? ?-wrapchar char? data"}
test {binary counts its arguments before the options/5} {binary encode hex x y} -error {wrong # args: should be "binary encode hex data"}
test {binary counts its arguments before the options/6} {binary decode base64 -strict x y} -error {wrong # args: should be "binary decode base64 ?options? data"}
test {binary counts its arguments before the options/7} {string length [binary decode base64 -foo]} 2
test {binary counts its arguments before the options/8} {binary decode base64 -strict -strict x} -error {wrong # args: should be "binary decode base64 ?options? data"}
