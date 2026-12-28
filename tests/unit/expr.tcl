# Tests of expr and integers, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {expr: integers and doubles/1} {expr {1 + 2 * 3}} 7
test {expr: integers and doubles/2} {expr {(1 + 2) * 3}} 9
test {expr: integers and doubles/3} {expr {7 / 2}} 3
test {expr: integers and doubles/4} {expr {-7 / 2}} -4
test {expr: integers and doubles/5} {expr {7 % 3}} 1
test {expr: integers and doubles/6} {expr {-7 % 3}} 2
test {expr: integers and doubles/7} {expr {7 % -3}} -2
test {expr: integers and doubles/8} {expr {7 / 2.0}} 3.5
test {expr: integers and doubles/9} {expr {1 / 0}} -error {divide by zero}
test {expr: integers and doubles/10} {expr {1.0 / 0}} Inf
test {expr: integers and doubles/11} {expr {2 ** 10}} 1024
test {expr: integers and doubles/12} {expr {2 ** 3 ** 2}} 512
test {expr: integers and doubles/13} {expr {-2 ** 2}} 4
test {expr: integers and doubles/14} {expr {2 ** -1}} 0
test {expr: integers and doubles/15} {expr {2.0 ** 0.5}} 1.4142135623730951
test {expr: pow is correctly rounded, as in tclsh (ztcl#2514)} {list [expr {pow(4.2110184692829, 9.174826475407379)}] [expr {10.65428608593265 ** -6.8275074599438845}] [expr {pow(15.041060361564654, 10.202993634251406)}] [expr {10.857005431715868 ** 7.38058169716065}]} {535357.2889205909 9.650944246209398e-8 1027459171796.1412 44069962.02339145}
test {expr: integers and doubles/16} {expr {1 << 4 | 1}} 17
test {expr: integers and doubles/17} {expr {0xff & ~0x0f}} 240
test {expr: integers and doubles/18} {expr {5 ^ 1}} 4
test {expr: integers and doubles/19} {expr {1.0}} 1.0
test {expr: integers and doubles/20} {expr {0.1 + 0.2}} 0.30000000000000004
test {expr: integers and doubles/21} {expr {1e3}} 1000.0
test {expr: integers and doubles/22} {expr {3 * 1.5}} 4.5
test {expr: integers and doubles/23} {expr {10 / 4 * 4}} 8
test {expr: integers and doubles/24} {expr {1 < 2}} 1
test {expr: integers and doubles/25} {expr {2 <= 1}} 0
test {expr: integers and doubles/26} {expr {1 == 1.0}} 1
test {expr: integers and doubles/27} {expr {"abc" < "abd"}} 1
test {expr: integers and doubles/28} {expr {"1" == "1.0"}} 1
test {expr: integers and doubles/29} {expr {"1" eq "1.0"}} 0
test {expr: integers and doubles/30} {expr {"a" ne "b"}} 1
test {expr: integers and doubles/31} {expr {1 ? "y" : "n"}} y
test {expr: integers and doubles/32} {expr {0 ? 1 : 0 ? 2 : 3}} 3
test {expr: integers and doubles/33} {expr {1 && 0 || 1}} 1
test {expr: integers and doubles/34} {expr {0 && [error no]}} 0
test {expr: integers and doubles/35} {expr {1 || [error no]}} 1
test {expr: integers and doubles/36} {expr {!0}} 1
test {expr: integers and doubles/37} {expr {!"true"}} 0
test {expr: integers and doubles/38} {expr {true && yes}} 1
test {expr: integers and doubles/39} {expr {off}} off
test {expr: integers and doubles/40} {expr {"0x10"}} 16
test {expr: integers and doubles/41} {expr {3eq2}} 0
test {expr: integers and doubles/42} {expr {!"a"}} -error {can't use non-numeric string as operand of "!"}
test {expr: integers and doubles/43} {variable v 3; proc f {} {variable v; incr v}; f} 4
test {expr: integers and doubles/44} {array set a {}; catch {set a(k)} m; set m} {can't read "a(k)": no such element in array}
test {expr: integers and doubles/45} {if 1 {set a 1} else {set a 2} extra} -error {wrong # args: extra words after "else" clause in "if" command}
test {expr: integers and doubles/46} {proc f {} {error boom}; catch {f}; set errorInfo} {boom
    while executing
"error boom"
    (procedure "f" line 1)
    invoked from within
"f"}
test {expr: integers and doubles/47} {catch {return -code error -errorcode X msg} r o; set o} {-errorcode X -code 1 -level 1}
test {expr: integers and doubles/48} {catch {return -code error -errorcode X -errorinfo EI m} r o; set o} {-errorcode X -errorinfo EI -code 1 -level 1 -errorline 1}
test {expr: integers and doubles/49} {catch {return -errorcode A -options {-errorcode B} -x 1 m} r o; set o} {-errorcode B -x 1 -code 0 -level 1}
test {expr: integers and doubles/50} {catch {return -code return -level 2 m} r o; set o} {-code 0 -level 3}
test {expr: integers and doubles/51} {list [catch {return -level 0 -code break foo} r] $r} {3 foo}
test {expr: integers and doubles/52} {list [catch {set a 5; break} r] $r} {3 {}}
test {expr: integers and doubles/53} {proc f {} {set s {error t}; catch $s; set ::errorInfo}; f} {t
    while executing
"error t"
    invoked from within
"catch $s"}
test {expr: integers and doubles/54} {proc f {} {catch {error t}; set ::errorInfo}; f} {t
    while executing
"error t"}
test {expr: integers and doubles/55} {set s {error t}; catch $s m; set errorInfo} {t
    while executing
"error t"}
test {expr: integers and doubles/56} {set tcl_platform(platform)} unix
test {expr: integers and doubles/57} {expr {2 in {1 2 3}}} 1
test {expr: integers and doubles/58} {expr {4 ni {1 2 3}}} 1
test {expr: integers and doubles/59} {set x 5; expr {$x * 2}} 10
test {expr: integers and doubles/60} {set x 5; expr $x*2} 10
test {expr: integers and doubles/61} {set x 5; expr $x * 2 + 1} 11
test {expr: integers and doubles/62} {set x " 5 "; expr {$x + 1}} 6
test {expr: integers and doubles/63} {set x 0x10; expr {$x + 1}} 17
test {expr: integers and doubles/64} {set x 0x10; list $x} 0x10
test {expr: integers and doubles/65} {expr {[llength {a b}] + 1}} 3
test {expr: integers and doubles/66} {expr {"a" + 1}} -error {can't use non-numeric string as operand of "+"}
test {expr: integers and doubles/67} {expr {1.5 % 2}} -error {can't use floating-point value as operand of "%"}
test {expr: integers and doubles/68} {expr {9223372036854775807 + 1}} 9223372036854775808
test {expr: integers and doubles/69} {expr {1 +}} -error {missing operand at _@_
in expression "1 +_@_"}

# max and min take any count of arguments, as in tclsh (#1058).
test {expr: math functions/1} {expr {abs(-3)}} 3
test {expr: math functions/2} {expr {abs(-3.5)}} 3.5
test {expr: math functions/3} {expr {int(3.9)}} 3
test {expr: math functions/4} {expr {int(-3.9)}} -3
test {expr: math functions/5} {expr {round(2.5)}} 3
test {expr: math functions/6} {expr {round(-2.5)}} -3
test {expr: math functions/7} {expr {double(3)}} 3.0
test {expr: math functions/8} {expr {sqrt(16)}} 4.0
test {expr: math functions/9} {expr {pow(2, 10)}} 1024.0
test {expr: math functions/10} {expr {max(1, 5, 3)}} 5
test {expr: math functions/11} {expr {min(1.5, 2)}} 1.5
test {expr: math functions/12} {expr {floor(2.7)}} 2.0
test {expr: math functions/13} {expr {ceil(2.1)}} 3.0
test {expr: math functions/14} {expr {fmod(7, 3)}} 1.0
test {expr: math functions/15} {expr {hypot(3, 4)}} 5.0
test {expr: math functions/16} {expr {atan2(0, 1)}} 0.0
test {expr: math functions/17} {expr {sin(0)}} 0.0
test {expr: math functions/18} {expr {clamp(5, 0, 3)}} 3.0 -ztcl {clamp is a math function of ztcl}
test {expr: math functions/19} {expr {lerp(0, 10, 0.5)}} 5.0 -ztcl {lerp is a math function of ztcl}
test {expr: math functions/20} {expr {noise3(1, 2, 3)}} 0.0 -ztcl {noise3 is a math function of ztcl}
test {expr: math functions/21} {expr {foo(1)}} -error {invalid command name "tcl::mathfunc::foo"}
test {expr: math functions/22} {expr {sqrt()}} -error {not enough arguments for math function "sqrt"}
test {expr: math functions/23} {expr {sqrt(1, 2)}} -error {too many arguments for math function "sqrt"}
test {expr: math functions/24} {tcl::mathfunc::max {*}[lrepeat 300 1] 2} 2
test {expr: math functions/25} {tcl::mathfunc::min {*}[lrepeat 300 1] 0} 0
test {expr: math functions/26} {expr "max([join [lrepeat 300 1] ,],5)"} 5
test {expr: math functions/27} {proc f {} { expr {max(1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63,64,65,66)} }; f} 66
test {expr: math functions/28} {expr {srand(1) == srand(1)}} 1

test {big integers follow the overflow of Tcl/1} {expr {2**64}} 18446744073709551616
test {big integers follow the overflow of Tcl/2} {expr {1<<64}} 18446744073709551616
test {big integers follow the overflow of Tcl/3} {expr {-9223372036854775808 - 1}} -9223372036854775809
test {big integers follow the overflow of Tcl/4} {expr {9223372036854775807 * 2}} 18446744073709551614
test {big integers follow the overflow of Tcl/5} {expr {0xFFFFFFFFFFFFFFFF}} 18446744073709551615
test {big integers follow the overflow of Tcl/6} {expr {~0xFFFFFFFFFFFFFFFF}} -18446744073709551616
test {big integers follow the overflow of Tcl/7} {expr {18446744073709551616 % 7}} 2
test {big integers follow the overflow of Tcl/8} {expr {(2**70) / (2**68)}} 4
test {big integers follow the overflow of Tcl/9} {expr {abs(-9223372036854775808)}} 9223372036854775808
test {big integers follow the overflow of Tcl/10} {expr {entier(1e30)}} 1000000000000000019884624838656
test {big integers follow the overflow of Tcl/11} {expr {wide(2**64 + 5)}} 5
test {big integers follow the overflow of Tcl/12} {expr {-340282366920938463463374607431768211457 | 0xFFFFFFFFFFFFFFFF}} -340282366920938463463374607431768211457
test {big integers follow the overflow of Tcl/13} {set i 9223372036854775807; incr i} 9223372036854775808
test {big integers follow the overflow of Tcl/14} {proc p {} {set i 9223372036854775807; incr i; incr i -1; return $i}; p} 9223372036854775807
test {big integers follow the overflow of Tcl/15} {set d {}; dict incr d k 9223372036854775807; dict incr d k; dict get $d k} 9223372036854775808
test {big integers follow the overflow of Tcl/16} {format %lld 18446744073709551616} 18446744073709551616
test {big integers follow the overflow of Tcl/17} {catch {expr {1 << 18446744073709551615}} r; set r} {integer value too large to represent}

# The values of tclsh 8.6.16.
test {the modulo of the smallest integer does not overflow} {set m -9223372036854775808; list [expr {$m % 3}] [expr {$m % -3}] [expr {$m % 7}] [expr {$m % 9223372036854775807}] [expr {7 % -3}] [expr {-7 % 3}]} {1 -2 6 9223372036854775806 -2 2}

# The values of tclsh 8.6.16 (#1605 to #1610).
test {arithmetic errors of bignums, isqrt, and entier have ARITH codes/1} {expr {36893488147419103232 % 0}} -error {divide by zero} -errorcode {ARITH DIVZERO {divide by zero}} -tcl 8.6
test {arithmetic errors of bignums, isqrt, and entier have ARITH codes/2} {expr {isqrt(-1)}} -error {square root of negative argument} -errorcode {ARITH DOMAIN {domain error: argument not in valid range}} -tcl 8.6
test {arithmetic errors of bignums, isqrt, and entier have ARITH codes/3} {expr {entier(3 / 4.9e-324)}} -error {integer value too large to represent} -errorcode {ARITH IOVERFLOW {integer value too large to represent}} -tcl 8.6
test {arithmetic errors of bignums, isqrt, and entier have ARITH codes/4} {expr {0 ** -36893488147419103232}} -error {exponentiation of zero by negative power} -errorcode {ARITH DOMAIN {exponentiation of zero by negative power}} -tcl 8.6
test {exp gives the nearest double/1} {list [expr {exp(1)}] [expr {exp(1) == 2.718281828459045}] [expr {exp(0.7900751946509565)}]} {2.718281828459045 1 2.2035621161105454}
test {format of a subnormal double has its exact digits/1} {list [format %e 4.9e-324] [format %g 4.9e-324] [format %.3e 1e-320] [format %.10g 2.2250738585072009e-308]} {4.940656e-324 4.94066e-324 1.000e-320 2.225073859e-308}
test {wide integers of 64 bits in Tcl 8.6/1} {list [string is wide -strict 9223372036854775808] [string is wide 18446744073709551615] [string is wide -strict -9223372036854775809] [string is wide 18446744073709551616]} {1 1 1 0} -tcl 8.6
test {wide integers of 64 bits in Tcl 8.6/2} {lsort -integer {18446744073709551615 1}} {18446744073709551615 1} -tcl 8.6
test {wide integers of 64 bits in Tcl 8.6/3} {lsort -integer {18446744073709551616 1}} -error {integer value too large to represent} -errorcode {ARITH IOVERFLOW {integer value too large to represent}} -tcl 8.6
test {incr checks the value before the increment/1} {set b k1; incr b 1.5} -error {expected integer but got "k1"} -errorcode {TCL VALUE INTEGER} -tcl 8.6
test {incr checks the value before the increment/2} {proc p {} {set c 1; incr c x}; p} -error {expected integer but got "x"} -errorcode {TCL VALUE INTEGER} -tcl 8.6
test {incr checks the value before the increment/3} {set D {k2 abc}; dict incr D k2} -error {expected integer but got "abc"} -errorcode {TCL VALUE INTEGER} -tcl 8.6
test {incr checks the value before the increment/4} {set b 1.5; incr b x} -error {expected integer but got "x"} -errorcode {TCL VALUE INTEGER} -tcl 8.6
test {sqrt of a negative number gives NaN to the next operator/1} {proc p1 {} {set f -2.5; expr {sqrt($f) ne 1}}; p1} 1
test {sqrt of a negative number gives NaN to the next operator/2} {expr {sqrt(-2.5)}} -error {domain error: argument not in valid range} -errorcode {ARITH DOMAIN {domain error: argument not in valid range}}
test {sqrt of a negative number gives NaN to the next operator/3} {expr {sqrt(-1) ? 1 : 0}} -error {floating point value is Not a Number} -errorcode {TCL VALUE DOUBLE NAN}
test {sqrt of a negative number gives NaN to the next operator/4} {expr {abs(sqrt(-1))}} -error {floating point value is Not a Number} -errorcode {TCL VALUE DOUBLE NAN} -tcl 8.6
test {string range past the end reads no last index/1} {proc p2 {} {set s abc; string range $s end+1 x}; p2} {}
test {string range past the end reads no last index/2} {string range abc 3 x} -error {bad index "x": must be integer?[+-]integer? or end?[+-]integer?}
test {expr/244 a word operator ends at a letter} {list [catch {expr {false eqfalse}} m] [lindex [split $m \n] 0] [expr {1eq1}] [expr {0b11eq3}]} {1 {invalid bareword "eqfalse"} 1 0}
test {expr/244 a string operator sees the text of a number literal} {list [expr {01 eq 1}] [expr {0x10 ne 16}] [expr {1e2 eq 100.0}] [expr {{1 01} > 0x10}] [expr {abs(0x10) in 16}] [expr {entier(0x10) eq "0x10"}]} {0 1 0 1 0 1}
test {expr/244 abs gives back its argument when it is not negative} {list [::tcl::mathfunc::abs { 0x0}] [::tcl::mathfunc::abs -0] [::tcl::mathfunc::abs -0.0] [::tcl::mathfunc::abs +3]} {{ 0x0} 0 0.0 +3}
test {expr/244 sqrt of an integer too big for a double} {expr {sqrt("1[string repeat 0 616]") == 1e308}} 1
test {expr/244 the errors of Tcl 8.6 for the argument of a function} {lmap e {abs("x") sin("") wide("08") max(1,"x") !"08"} {catch {expr $e} m; list $m $::errorCode}} {{{expected number but got "x"} {TCL VALUE NUMBER}} {{expected floating-point number but got ""} {TCL VALUE NUMBER}} {{expected number but got "08" (looks like invalid octal number)} {TCL VALUE NUMBER}} {{expected floating-point number but got "x"} NONE} {{can't use invalid octal number as operand of "!"} {ARITH DOMAIN {invalid octal number}}}} -tcl 8.6
test {a one-element list that needs quoting is no number} {catch {expr {[list { 5}]+1}} m; set m} {cannot use a list as left operand of "+"} -tcl 9.1
test {a one-element list whose element needs no quoting is that number} {expr {[list 5]+1}} 6
test {unary plus on a NaN literal gives the error of Tcl} {catch {expr {(+(NaN)) ne 1}} m; set m} {cannot use non-numeric floating-point value "NaN" as operand of "+"} -tcl 9.1

# An integer of more than 1,024 bits keeps its binary form (ztcl#2643). A
# script sees the same text and the same results as with a shorter one. The
# expected results are from tclsh 8.6.14.
test {a long integer has the text and the results of a short one (ztcl#2643)/1} {set r {}; foreach e {1023 1024 1025 4000} {foreach s {1 -1} {set a [expr {$s * (1 << $e)}]; set t [string range $a 0 end]; lappend r [expr {$a == $t}] [expr {$a eq $t}] [string length $a] [expr {$a - $t}] [expr {$a / ($s * (1 << ($e - 3)))}] [expr {-$a == $s * -(1 << $e)}] [expr {~$a + 1 == -$a}] [expr {abs($a) >> $e}]}}; set r} {1 1 308 0 8 1 1 1 1 1 309 0 8 1 1 1 1 1 309 0 8 1 1 1 1 1 310 0 8 1 1 1 1 1 309 0 8 1 1 1 1 1 310 0 8 1 1 1 1 1 1205 0 8 1 1 1 1 1 1206 0 8 1 1 1}
test {a long integer has the text and the results of a short one (ztcl#2643)/2} {set a [expr {1 << 1200}]; set n [expr {-$a}]; list [expr {double($a)}] [expr {double($n)}] [expr {$a > 1e308}] [expr {$n < -1e308}] [expr {max($a, 1, $n) == $a}] [expr {isqrt($a) == 1 << 600}] [expr {$a ? "yes" : "no"}] [expr {!$a}] [string is entier -strict $a] [string is wideinteger -strict $a] [string is double -strict $a] [string is list $a] [llength $a] [expr {wide($a + 5)}]} {Inf -Inf 1 1 1 1 yes 0 1 0 1 1 1 5} -tcl 8.6
test {a long integer has the text and the results of a short one (ztcl#2643)/3} {set a [expr {(1 << 1200) + 1}]; set b [expr {-$a}]; set d [dict create $a x]; list [string range [format %lld $a] 0 9] [string range [format %+lld $a] 0 9] [string range [format %lld $b] 0 9] [string length [format %llx $a]] [string range [format %llx $b] 0 5] [format %e $a] [dict get $d [string range $a 0 end]] [expr {[incr a] - 2 == 1 << 1200}] [string range [list $a $b] 0 5] [string compare $a [string cat $a]] [expr {[lindex [list $b] 0 0 0] eq $b}]} {1721847945 +172184794 -172184794 301 -10000 inf x 1 172184 0 1}
test {log10 of a number below the smallest normal one (num-5)} {lmap x {1e-310 7.3e-315 4e-320 5e-324 1e-308} {expr {log10($x)}}} {-310.0 -314.1366771399217 -319.39794484362005 -323.3062153431158 -308.0}
test {expr: a constant in parentheses keeps its text (num-8) 8.6} {list [expr {(0x10)}] [expr {(1 ? 0x10 : 2)}] [expr {1 ? 0x10 : 2}] [expr {(1e3)}] [expr {0x10}] [expr {+(0x10)}] [expr {-(0x10)}] [expr {(0x10) + 0}]} {0x10 0x10 16 1e3 16 16 -16 16} -tcl 8.6
test {expr: a constant in parentheses keeps its text (num-8) 9.1} {list [expr {(0x10)}] [expr {(1 ? 0x10 : 2)}] [expr {1 ? 0x10 : 2}] [expr {(1e3)}] [expr {0x10}] [expr {+(0x10)}] [expr {-(0x10)}] [expr {(0x10) + 0}]} {0x10 0x10 16 1e3 16 16 -16 16} -tcl 9.1
test {expr: a list of one word gives a number (num-7) 8.6} {list [expr {[list 0x10]}] [expr {[list 1.50]}] [catch {expr {[list NaN]}} m] $m} {16 1.5 1 {domain error: argument not in valid range}} -tcl 8.6
test {expr: a list of one word gives a number (num-7) 9.1} {list [expr {[list 0x10]}] [expr {[list 1.50]}] [catch {expr {[list NaN]}} m] $m} {16 1.5 1 {domain error: argument not in valid range}} -tcl 9.1
test {expr: a proc gives the same for a constant in parentheses and a list of one word 8.6} {proc p {} {list [expr {(0x10)}] [expr {[list 0x10]}] [expr {+(0x10)}]}; p} {0x10 16 16} -tcl 8.6
test {expr: a proc gives the same for a constant in parentheses and a list of one word 9.1} {proc p {} {list [expr {(0x10)}] [expr {[list 0x10]}] [expr {+(0x10)}]}; p} {0x10 16 16} -tcl 9.1
test {expr: eq, ne, in, and ni have the rank of == 8.6} {list [expr {"b" eq "a" == 0}] [expr {"b" eq "a" != 1}] [expr {"b" ne "a" == 0}] [expr {1 in 1 == 0}] [expr {3 in 2 eq 0}] [expr {3 ni 2 == 0}] [expr {1 == 1 eq 1}]} {1 1 0 0 1 0 1} -tcl 8.6
test {expr: eq, ne, in, and ni have the rank of == 9.1} {list [expr {"b" eq "a" == 0}] [expr {"b" eq "a" != 1}] [expr {"b" ne "a" == 0}] [expr {1 in 1 == 0}] [expr {3 in 2 eq 0}] [expr {3 ni 2 == 0}] [expr {1 == 1 eq 1}]} {1 1 0 0 1 0 1} -tcl 9.1
test {expr: a branch of ?: keeps the text of a constant when both ends are operators 8.6} {set x 3; list [expr {1 + 2 ? 1.50 : -{ 5}}] [expr {1+2 ? 1.50 : 5}] [expr {$x+1 ? 0x10 : -$x}] [expr {$x ? 1.50 : -$x}] [expr {!1e3 ? 5 : 07 ? "0x10" : 0}]} {1.50 1.5 0x10 1.5 16} -tcl 8.6
test {expr: a branch of ?: keeps the text of a constant when both ends are operators 9.1} {set x 3; list [expr {1 + 2 ? 1.50 : -{ 5}}] [expr {1+2 ? 1.50 : 5}] [expr {$x+1 ? 0x10 : -$x}] [expr {$x ? 1.50 : -$x}] [expr {!1e3 ? 5 : 07 ? "0x10" : 0}]} {1.50 1.5 0x10 1.5 16} -tcl 9.1
test {expr: an expression in a variable makes a number of a constant in parentheses 8.6} {set e (0x10); set f {1+2 ? 1.50 : -5}; list [expr $e] [expr {(0x10)}] [expr $f] [proc p {e} {expr $e}; p (1e3)]} {16 0x10 1.50 1000.0} -tcl 8.6
test {expr: an expression in a variable makes a number of a constant in parentheses 9.1} {set e (0x10); set f {1+2 ? 1.50 : -5}; list [expr $e] [expr {(0x10)}] [expr $f] [proc p {e} {expr $e}; p (1e3)]} {16 0x10 1.50 1000.0} -tcl 9.1
test {expr: the error of an integer operator has the text of the script} {list [catch {expr {5 % 1e3}} m] $m [catch {expr {~(1.50)}} m] $m} {1 {cannot use floating-point value "1e3" as right operand of "%"} 1 {cannot use floating-point value "1.50" as operand of "~"}} -tcl 9.1
