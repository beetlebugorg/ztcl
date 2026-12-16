# Tests of the parser, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {the parser: words, quotes, and braces/1} {list a b c} {a b c}
test {the parser: words, quotes, and braces/2} {list {a b} c} {{a b} c}
test {the parser: words, quotes, and braces/3} {list "a b" c} {{a b} c}
test {the parser: words, quotes, and braces/4} {set x 5; list "x is $x"} {{x is 5}}
test {the parser: words, quotes, and braces/5} {set x 5; list {x is $x}} {{x is $x}}
test {the parser: words, quotes, and braces/6} {list a{b}c} {a{b}c}
test {the parser: words, quotes, and braces/7} {list {a {b c} d}} {{a {b c} d}}
test {the parser: words, quotes, and braces/8} {llength {a {b c} d}} 3
test {the parser: words, quotes, and braces/9} {list {a\}b}} {{a\}b}}
test {the parser: words, quotes, and braces/10} {list a;list b} b
test {the parser: words, quotes, and braces/11} {list a\ b} {{a b}}
test {the parser: words, quotes, and braces/12} "list a \\
   b" {a b}
test {the parser: words, quotes, and braces/13} "set x {a\\
    b}" {a b}
test {the parser: words, quotes, and braces/14} "set x \"a\\
    b\"" {a b}
test {the parser: words, quotes, and braces/15} {list {a}b} -error {extra characters after close-brace}
test {the parser: words, quotes, and braces/16} {list "a"b} -error {extra characters after close-quote}
test {the parser: words, quotes, and braces/17} "list {a" -error {missing close-brace}
test {the parser: words, quotes, and braces/18} {list "a} -error {missing "}
test {the parser: words, quotes, and braces/19} {list [list a} -error {missing close-bracket}
test {the parser: words, quotes, and braces/20} {list a"b"c} {a\"b\"c}
test {the parser: words, quotes, and braces/21} {} {}
test {the parser: words, quotes, and braces/22} {  
 ; ;
} {}

test {the parser: substitutions/1} {set a 1; set b $a$a} 11
test {the parser: substitutions/2} {set a 1; set b ${a}x} 1x
test {the parser: substitutions/3} {set a(k) v; set b $a(k)} v
test {the parser: substitutions/4} {set i k; set a(k) v; set b $a($i)} v
test {the parser: substitutions/5} {set {a(x y)} v; set i {x y}; set b $a($i)} v
test {the parser: substitutions/6} {set {a b} 3; set c ${a b}} 3
test {the parser: substitutions/7} {set x [list a b][list c]} {a bc}
test {the parser: substitutions/8} {set x [set y 3; set z 4]} 4
test {the parser: substitutions/9} {set x a[]b} ab
test {the parser: substitutions/10} {set x $} {$}
test {the parser: substitutions/11} {set x a$} {a$}
test {the parser: substitutions/12} {set x "$ a"} {$ a}
test {the parser: substitutions/13} {set x \$a} {$a}
test {the parser: substitutions/14} {set x \[a\]} {[a]}
test {the parser: substitutions/15} {set x \x41\u0042\103\n} {ABC
}
test {the parser: substitutions/16} {set x \q} q
test {the parser: substitutions/17} {set x "a [list b c] d"} {a b c d}
test {the parser: substitutions/18} {set x "[set y "in]ner"]"} {in]ner}
test {the parser: substitutions/19} {set x {[not run]}} {[not run]}
test {the parser: substitutions/20} {set nope} -error {can't read "nope": no such variable}
test {the parser: substitutions/21} {set x $nope} -error {can't read "nope": no such variable}
test {the parser: substitutions/22} {namespace eval a {}; set a::b 4; set c $a::b} 4

test {the parser: expansion and comments/1} {set l {a b c}; list {*}$l} {a b c}
test {the parser: expansion and comments/2} {set l {a b c}; llength [list {*}$l {*}$l x]} 7
test {the parser: expansion and comments/3} {list {*}{a b} {*}[list c d]} {a b c d}
test {the parser: expansion and comments/4} {list {*}} *
test {the parser: expansion and comments/5} {set l {}; list {*}$l} {}
test {the parser: expansion and comments/6} {{*}{set x 9}} 9
test {the parser: expansion and comments/7} {# a comment
set x 1} 1
test {the parser: expansion and comments/8} {set x 1 ;# a comment} 1
test {the parser: expansion and comments/9} {set x #no} {#no}
test {the parser: expansion and comments/10} "# a comment \\
 continues
set x 2" 2
test {the parser: expansion and comments/11} {set x {
# in braces
}} {
# in braces
}

test {a literal word with the text of a double keeps its string/1} {proc t {} {set l [lrepeat 2 0.0]; list $l [string length [lindex $l 0]] [string is double [lindex $l 0]] [catch {lindex {a b} 0.0} e] $e}; t; t} {{0.0 0.0} 3 1 1 {bad index "0.0": must be integer?[+-]integer? or end?[+-]integer?}}
test {a literal word with the text of a double keeps its string/2} {proc t {} {list 1.50 1e3 0.1 -0.0 2.5 [string length 2.5] [dict get [dict create 1.5 a] 1.5] [catch {incr x 1.0} e] $e}; t; t} {1.50 1e3 0.1 -0.0 2.5 3 a 1 {expected integer but got "1.0"}}

# A call for each level ran off the native stack with 100,000 levels.
test {a variable reference has a limit of 200 nested array indexes/1} {catch {subst [string repeat {$a(} 100000]} r; set r} {too many nested array indexes} -notclsh {tclsh runs off the native stack}
test {a variable reference has a limit of 200 nested array indexes/2} {catch {eval "set q \"[string repeat {$a(} 100000]\""} r} 1 -interp same -notclsh {tclsh runs off the native stack}
# 200 levels parse, and 201 do not.
test {a variable reference has a limit of 200 nested array indexes/3} {subst "\$a($deep)"} x -setup {set a(x) x; set deep x; for {set i 0} {$i < 199} {incr i} {set deep "\$a($deep)"}} -interp same -notclsh {tclsh runs off the native stack}
test {a variable reference has a limit of 200 nested array indexes/4} {catch {subst "\$a(\$a($deep))"} r; set r} {too many nested array indexes} -interp same -notclsh {tclsh runs off the native stack}
# The count goes back after each index: 300 indexes side by side.
test {a variable reference has a limit of 200 nested array indexes/5} {string length [subst [string repeat {$a(x)} 300]]} 300 -interp same -notclsh {tclsh runs off the native stack}

# In Tcl 9.1 an array index with no close paren is complete only when a
# quote with no backslash follows its open paren (parse-15.17, 15.38).
test {info complete of an open array index} {lmap s [list {word $a(} {a b "c $dd("} {a b "c $dd(x} {$a("} {"$a(\"} {[set $a(]} {x $a(b"c}] {info complete $s}} {0 1 0 1 0 0 1} -tcl 9.1
