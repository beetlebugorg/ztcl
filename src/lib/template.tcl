# SPDX-License-Identifier: BSD-2-Clause
#
# The package ztcl::template 1.0: templates in the style of Handlebars
# for Tcl values. src/tcllib.zig has this file.
#
# How a template works:
#
# 1. Scan. The text becomes a list of tokens: text, and tags between
#    {{ and }}. A tag is an expression ({{x}}), a raw expression
#    ({{{x}}} or {{& x}}), a block open ({{#x}}) or an inverse open
#    ({{^x}}), {{else}}, a block close ({{/x}}), a partial ({{> x}}),
#    or a comment ({{! x}} or {{!-- x --}}). A ~ next to the braces
#    removes the white space on that side. A block tag, a comment, or a
#    partial that is alone on its line takes the line with it, as in
#    Handlebars, so a template can put each tag on a line of its own.
# 2. Parse. The tokens become a tree of blocks. The words of a tag are
#    paths (a.b, this, ../a, @index, @root.a), strings, numbers,
#    sub-expressions in parentheses, hash pairs key=value, and the block
#    parameters of "as |a b|".
# 3. Compile. The tree becomes the body of a Tcl proc that appends to a
#    string. A path becomes a call of Value, which reads the stack of
#    contexts at run time. The proc is made once for each text, so a
#    second render of a template costs only the run of its proc.
#
# Tcl values have no type: a dict and a list of an even length can be
# the same string. So the template says which one it reads: a path step
# reads a key of a dict, or with a number, an element of a list;
# {{#each x}} walks a list; and {{#each x as |value key|}} on a value
# that is a dict walks its keys only when the block has two parameters
# and the tag says "pairs": {{#each pairs x as |value key|}}. A value is
# false in {{#if}} when it is empty, 0, or false.

namespace eval ::ztcl::template {
    variable count 0
    variable cache
    variable partials
    variable helpers
    array set cache {}
    array set partials {}
    array set helpers {}
    namespace export compile render eval partial helper
    namespace ensemble create -subcommands {compile render eval partial helper}
}

# ---- Scan -------------------------------------------------------------

# Gives the tokens of a text: {text STRING} and
# {tag KIND CONTENT STRIPLEFT STRIPRIGHT}.
proc ::ztcl::template::Scan {text} {
    set out {}
    set at 0
    set n [string length $text]
    while {$at < $n} {
        set i [string first "\{\{" $text $at]
        if {$i < 0} {
            lappend out [list text [string range $text $at end]]
            break
        }
        # A backslash before the two open braces makes them text.
        if {$i > 0 && [string index $text [expr {$i - 1}]] eq "\\"} {
            lappend out [list text [string range $text $at [expr {$i - 2}]]\{\{]
            set at [expr {$i + 2}]
            continue
        }
        if {$i > $at} {lappend out [list text [string range $text $at [expr {$i - 1}]]]}
        set j [expr {$i + 2}]
        set raw 0
        if {[string index $text $j] eq "\{"} {set raw 1; incr j}
        set sl 0
        if {[string index $text $j] eq "~"} {set sl 1; incr j}
        if {[string range $text $j [expr {$j + 2}]] eq "!--"} {
            set e [string first "--" $text [expr {$j + 3}]]
            while {$e >= 0 && ![regexp -start [expr {$e + 2}] {\A~?\}\}} $text]} {
                set e [string first "--" $text [expr {$e + 1}]]
            }
            if {$e < 0} {Fail "a comment with no end at [Where $text $i]"}
            set k [expr {$e + 2}]
            set sr 0
            if {[string index $text $k] eq "~"} {set sr 1; incr k}
            lappend out [list tag ! "" $sl $sr]
            set at [expr {$k + 2}]
            continue
        }
        set close [expr {$raw ? "\}\}\}" : "\}\}"}]
        set e [string first $close $text $j]
        if {$e < 0} {Fail "a tag with no end at [Where $text $i]"}
        set body [string range $text $j [expr {$e - 1}]]
        set sr 0
        if {[string index $body end] eq "~"} {set sr 1; set body [string range $body 0 end-1]}
        set body [string trim $body]
        set at [expr {$e + [string length $close]}]
        if {$raw} {
            lappend out [list tag & $body $sl $sr]
            continue
        }
        set c [string index $body 0]
        switch -- $c {
            # - / - ^ - > - ! - & {
                lappend out [list tag $c [string trim [string range $body 1 end]] $sl $sr]
            }
            default {
                if {$body eq "else" || [string match "else *" $body]} {
                    lappend out [list tag else [string trim [string range $body 4 end]] $sl $sr]
                } else {
                    lappend out [list tag = $body $sl $sr]
                }
            }
        }
    }
    return [Trim $out]
}

proc ::ztcl::template::Where {text i} {
    set line [expr {[regexp -all \n [string range $text 0 $i]] + 1}]
    return "line $line"
}

proc ::ztcl::template::Fail {msg} {
    return -code error -errorcode {ZTCL TEMPLATE} $msg
}

# Applies the ~ marks and the rule of the standalone lines to the
# tokens. The rule looks at the text as it was, so two block tags on
# two lines that follow each other are both alone on their lines.
proc ::ztcl::template::Trim {tokens} {
    set n [llength $tokens]
    set alone {}
    for {set i 0} {$i < $n} {incr i} {
        set t [lindex $tokens $i]
        set ok 0
        if {[lindex $t 0] eq "tag" && [lindex $t 1] in {# / ^ else ! >}} {
            set b [expr {$i > 0 ? [lindex $tokens $i-1] : {text {}}}]
            set a [expr {$i + 1 < $n ? [lindex $tokens $i+1] : {text {}}}]
            if {[lindex $b 0] eq "text" && [lindex $a 0] eq "text"
                    && [regexp {(?:^|\n)[ \t]*$} [lindex $b 1]]
                    && ([string first \n [lindex $b 1]] >= 0 || $i <= 1)
                    && [regexp {^[ \t]*(?:\r?\n|$)} [lindex $a 1]]
                    && ([string first \n [lindex $a 1]] >= 0 || $i + 2 >= $n)} {
                set ok 1
            }
        }
        lappend alone $ok
    }
    for {set i 0} {$i < $n} {incr i} {
        set t [lindex $tokens $i]
        if {[lindex $t 0] ne "tag"} continue
        lassign $t - kind - sl sr
        if {[lindex $alone $i]} {
            if {$i > 0} {
                set b [lindex $tokens $i-1 1]
                regsub {[ \t]*$} $b {} b
                lset tokens $i-1 1 $b
            }
            if {$i + 1 < $n} {
                set a [lindex $tokens $i+1 1]
                regsub {^[ \t]*\r?\n?} $a {} a
                lset tokens $i+1 1 $a
            }
        }
        if {$sl && $i > 0 && [lindex $tokens $i-1 0] eq "text"} {
            lset tokens $i-1 1 [string trimright [lindex $tokens $i-1 1]]
        }
        if {$sr && $i + 1 < $n && [lindex $tokens $i+1 0] eq "text"} {
            lset tokens $i+1 1 [string trimleft [lindex $tokens $i+1 1]]
        }
    }
    return $tokens
}

# ---- Parse ------------------------------------------------------------

# The words of the content of a tag. Each word is {path SPEC},
# {lit VALUE}, {sub WORDS}, or {hash KEY WORD}; "as |a b|" gives a
# final {params {a b}}.
proc ::ztcl::template::Words {s} {
    set words {}
    set i 0
    set n [string length $s]
    while {$i < $n} {
        set c [string index $s $i]
        if {[string is space $c]} {incr i; continue}
        if {$c eq ")"} {Fail "a ) with no ( in \"$s\""}
        if {[regexp -start $i {\Aas\s+\|([^|]*)\|} $s m p]} {
            lappend words [list params [regexp -all -inline {\S+} $p]]
            incr i [string length $m]
            continue
        }
        set key ""
        if {[regexp -start $i {\A([A-Za-z_][\w-]*)=} $s m key]} {incr i [string length $m]}
        set c [string index $s $i]
        if {$c eq "\"" || $c eq "'"} {
            set e [string first $c $s [expr {$i + 1}]]
            if {$e < 0} {Fail "a string with no end in \"$s\""}
            set w [list lit [string range $s [expr {$i + 1}] [expr {$e - 1}]]]
            set i [expr {$e + 1}]
        } elseif {$c eq "("} {
            set depth 0
            set e $i
            for {} {$e < $n} {incr e} {
                set d [string index $s $e]
                if {$d eq "("} {incr depth} elseif {$d eq ")"} {incr depth -1; if {$depth == 0} break}
            }
            if {$depth != 0} {Fail "a ( with no ) in \"$s\""}
            set w [list sub [Words [string range $s [expr {$i + 1}] [expr {$e - 1}]]]]
            set i [expr {$e + 1}]
        } else {
            regexp -start $i {\A[^\s()]+} $s tok
            incr i [string length $tok]
            if {[regexp {^-?\d+(\.\d+)?$} $tok]} {
                set w [list lit $tok]
            } elseif {$tok in {true false}} {
                set w [list lit [expr {$tok eq "true"}]]
            } elseif {$tok in {null undefined}} {
                set w [list lit ""]
            } else {
                set w [list path [Path $tok]]
            }
        }
        if {$key ne ""} {lappend words [list hash $key $w]} else {lappend words $w}
    }
    return $words
}

# The spec of a path: {KIND DEPTH STEPS}. KIND is ctx, data (an @ name),
# or root (@root).
proc ::ztcl::template::Path {tok} {
    set depth 0
    while {[string match ../* $tok]} {incr depth; set tok [string range $tok 3 end]}
    set kind ctx
    if {[string match @root* $tok]} {
        set kind root
        set tok [string trimleft [string range $tok 5 end] ./]
    } elseif {[string index $tok 0] eq "@"} {
        set kind data
        set tok [string range $tok 1 end]
    }
    set steps {}
    foreach s [split [string map {/ .} $tok] .] {
        if {$s eq "" || $s eq "this"} continue
        lappend steps [string trim $s {[]}]
    }
    return [list $kind $depth $steps]
}

# Builds the tree: a list of nodes {text S}, {expr ESC WORDS},
# {block NAME WORDS BODY ELSE}, {partial WORDS}.
proc ::ztcl::template::Parse {tokens} {
    set stack {}
    set cur {}
    foreach t $tokens {
        if {[lindex $t 0] eq "text"} {
            if {[lindex $t 1] ne ""} {lappend cur [list text [lindex $t 1]]}
            continue
        }
        lassign $t - kind body
        switch -- $kind {
            ! {}
            = {lappend cur [list expr 1 [Words $body]]}
            & {lappend cur [list expr 0 [Words $body]]}
            > {lappend cur [list partial [Words $body]]}
            # - ^ {
                set words [Words $body]
                set name [lindex $words 0]
                if {[lindex $name 0] ne "path" || [llength [lindex $name 1 2]] != 1} {Fail "a block needs a name: \{\{$kind$body\}\}"}
                set name [lindex $name 1 2 0]
                if {$kind eq "^"} {set words [list [list path {ctx 0 {}}] {*}$words]; set name ^}
                lappend stack [list $cur $name [lrange $words 1 end] {} 0 0]
                set cur {}
            }
            else {
                if {![llength $stack]} {Fail "\{\{else\}\} outside a block"}
                set top [lindex $stack end]
                if {[lindex $top 4]} {Fail "two \{\{else\}\} in the block [lindex $top 1]"}
                lset stack end 3 $cur
                lset stack end 4 1
                set cur {}
                # An else with a block name (else if x): a block in the else part, which the
                # close of the outer block closes too.
                if {$body ne ""} {
                    set words [Words $body]
                    set name [lindex $words 0 1 2 0]
                    if {[lindex $words 0 0] ne "path" || $name eq ""} {Fail "a bad \{\{else $body\}\}"}
                    lappend stack [list {} $name [lrange $words 1 end] {} 0 1]
                }
            }
            / {
                while 1 {
                    if {![llength $stack]} {Fail "\{\{/$body\}\} with no open block"}
                    lassign [lindex $stack end] outer name words body2 haselse chained
                    set stack [lrange $stack 0 end-1]
                    if {!$chained && $name ne "^" && $name ne $body} {Fail "\{\{/$body\}\} closes the block $name"}
                    if {$haselse} {set main $body2; set inv $cur} else {set main $cur; set inv {}}
                    set cur $outer
                    lappend cur [list block $name $words $main $inv]
                    if {!$chained} break
                }
            }
        }
    }
    if {[llength $stack]} {Fail "the block [lindex $stack end 1] has no \{\{/[lindex $stack end 1]\}\}"}
    return $cur
}

# ---- Compile ----------------------------------------------------------

# The Tcl code of a word, as one command substitution or one literal.
proc ::ztcl::template::Code {w} {
    switch -- [lindex $w 0] {
        lit {return [list [lindex $w 1]]}
        path {return "\[::ztcl::template::Value \$ctx \$vars \$root [list [lindex $w 1]]\]"}
        sub {return [Call [lindex $w 1]]}
        hash {Fail "a hash pair is only for a helper"}
    }
}

# The code of an expression: a helper call when the first word names
# a helper or has arguments, else a path.
proc ::ztcl::template::Call {words} {
    set head [lindex $words 0]
    set args {}
    set hash {}
    foreach w [lrange $words 1 end] {
        if {[lindex $w 0] eq "hash"} {
            lappend hash [list [lindex $w 1]] [Code [lindex $w 2]]
        } elseif {[lindex $w 0] eq "params"} {
            Fail "block parameters are only for #each and #with"
        } else {
            lappend args [Code $w]
        }
    }
    if {[lindex $head 0] eq "path" && [lindex $head 1 0] eq "ctx" && [lindex $head 1 1] == 0
            && [llength [lindex $head 1 2]] == 1} {
        set name [lindex $head 1 2 0]
        if {[llength $args] || [llength $hash]} {
            set h [expr {[llength $hash] ? "\[list [join $hash]\]" : "{}"}]
            return "\[::ztcl::template::Helper [list $name] $h [join $args]\]"
        }
        return "\[::ztcl::template::Lookup \$ctx \$vars \$root [list $name] [list [lindex $head 1]]\]"
    }
    if {[llength $args] || [llength $hash]} {Fail "only a helper takes arguments"}
    return [Code $head]
}

proc ::ztcl::template::Gen {nodes} {
    variable n
    set code ""
    foreach node $nodes {
        switch -- [lindex $node 0] {
            text {append code "append out [list [lindex $node 1]]\n"}
            expr {
                set e [Call [lindex $node 2]]
                if {[lindex $node 1]} {set e "\[::ztcl::template::Escape $e\]"}
                append code "append out $e\n"
            }
            partial {
                set words [lindex $node 1]
                set name [lindex $words 0]
                if {[lindex $name 0] eq "lit"} {set name [lindex $name 1]} else {set name [join [lindex $name 1 2] .]}
                set c {[lindex $ctx end]}
                if {[llength $words] > 1} {set c [Code [lindex $words 1]]}
                append code "append out \[::ztcl::template::Partial [list $name] $c \$vars \$root\]\n"
            }
            block {append code [Block {*}[lrange $node 1 end]]}
        }
    }
    return $code
}

proc ::ztcl::template::Block {name words body inv} {
    variable n
    set k [incr n]
    set params {}
    if {[lindex $words end 0] eq "params"} {
        set params [lindex $words end 1]
        set words [lrange $words 0 end-1]
    }
    set pairs 0
    if {$name eq "each" && [lindex $words 0] eq {path {ctx 0 pairs}} && [llength $words] == 2} {
        set pairs 1
        set words [lrange $words 1 end]
    }
    if {![llength $words]} {Fail "the block $name needs a value"}
    set v [Call $words]
    set b [Gen $body]
    set e [Gen $inv]
    switch -- $name {
        if {return "if {\[::ztcl::template::True $v\]} {\n$b} else {\n$e}\n"}
        unless - ^ {return "if {!\[::ztcl::template::True $v\]} {\n$b} else {\n$e}\n"}
        with {
            set bp ""
            if {[llength $params]} {set bp "dict set vars [list =[lindex $params 0]] \$_w$k\n"}
            return "set _w$k $v\nif {\[::ztcl::template::True \$_w$k\]} {\nset _c$k \$ctx\nset _d$k \$vars\nlappend ctx \$_w$k\n${bp}$b\nset ctx \$_c$k\nset vars \$_d$k\n} else {\n$e}\n"
        }
        each {
            set p1 [lindex $params 0]
            set p2 [lindex $params 1]
            set bp ""
            if {$p1 ne ""} {append bp "dict set vars [list =$p1] \$_v$k\n"}
            if {$pairs} {
                if {$p2 ne ""} {append bp "dict set vars [list =$p2] \$_k$k\n"}
                set loop "foreach {_k$k _v$k} \$_l$k"
                set n2 "\[dict size \$_l$k\]"
                set key "dict set vars key \$_k$k\n"
            } else {
                if {$p2 ne ""} {append bp "dict set vars [list =$p2] \$_i$k\n"}
                set loop "foreach _v$k \$_l$k"
                set n2 "\[llength \$_l$k\]"
                set key ""
            }
            return "set _l$k $v\nset _n$k $n2\nset _i$k 0\nset _c$k \$ctx\nset _d$k \$vars\n$loop {\nset ctx \$_c$k\nlappend ctx \$_v$k\nset vars \$_d$k\ndict set vars index \$_i$k\ndict set vars first \[expr {\$_i$k == 0}\]\ndict set vars last \[expr {\$_i$k == \$_n$k - 1}\]\n$key$bp$b\nincr _i$k\n}\nset ctx \$_c$k\nset vars \$_d$k\nif {\$_n$k == 0} {\n$e}\n"
        }
        default {Fail "no block helper \"$name\": the blocks are if, unless, each, and with"}
    }
}

# ---- Run --------------------------------------------------------------

# The value of a path in the stack of contexts.
proc ::ztcl::template::Value {ctx vars root spec} {
    lassign $spec kind depth steps
    switch -- $kind {
        root {set v $root}
        data {
            set first [lindex $steps 0]
            if {![dict exists $vars $first]} {return ""}
            set v [dict get $vars $first]
            set steps [lrange $steps 1 end]
        }
        ctx {
            if {$depth >= [llength $ctx]} {return ""}
            set v [lindex $ctx end-$depth]
            # A block parameter hides a key of the context.
            set first [lindex $steps 0]
            if {$depth == 0 && $first ne "" && [dict exists $vars =$first]} {
                set v [dict get $vars =$first]
                set steps [lrange $steps 1 end]
            }
        }
    }
    foreach s $steps {
        if {![catch {dict exists $v $s} has] && $has} {
            set v [dict get $v $s]
        } elseif {[string is integer -strict $s] && ![catch {llength $v} len] && $s >= 0 && $s < $len} {
            set v [lindex $v $s]
        } else {
            return ""
        }
    }
    return $v
}

# A name with no arguments: a helper of that name, else a path.
proc ::ztcl::template::Lookup {ctx vars root name spec} {
    variable helpers
    if {[info exists helpers($name)] && ![dict exists $vars =$name]} {
        return [{*}$helpers($name)]
    }
    return [Value $ctx $vars $root $spec]
}

proc ::ztcl::template::Helper {name hash args} {
    variable helpers
    if {![info exists helpers($name)]} {Fail "no helper \"$name\""}
    if {[llength $hash]} {return [{*}$helpers($name) {*}$args $hash]}
    return [{*}$helpers($name) {*}$args]
}

proc ::ztcl::template::True {v} {
    return [expr {$v ne "" && $v ne "0" && $v ne "false"}]
}

proc ::ztcl::template::Escape {s} {
    string map {& &amp; < &lt; > &gt; \" &quot; ' &#x27; ` &#x60; = &#x3D;} $s
}

proc ::ztcl::template::Partial {name data vars root} {
    variable partials
    if {![info exists partials($name)]} {Fail "no partial \"$name\""}
    return [$partials($name) $data $root]
}

# ---- Commands ---------------------------------------------------------

# ztcl::template compile TEXT
# Gives the name of a command that renders the template: CMD DATA.
proc ::ztcl::template::compile {text} {
    variable cache
    variable count
    variable n 0
    if {[info exists cache($text)]} {return $cache($text)}
    set body [Gen [Parse [Scan $text]]]
    set name ::ztcl::template::t[incr count]
    proc $name {data {root \0}} "if {\$root eq \"\\0\"} {set root \$data}\nset ctx \[list \$data\]\nset vars {}\nset out {}\n${body}return \$out"
    set cache($text) $name
    return $name
}

# ztcl::template render TEXT DATA
proc ::ztcl::template::render {text data} {
    return [[compile $text] $data]
}

# ztcl::template eval TEXT ?DATA?
# Renders TEXT with the variables of the caller as the context, when no
# DATA is given.
proc ::ztcl::template::eval {text args} {
    if {[llength $args] > 1} {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::template eval text ?data?\""}
    if {[llength $args]} {return [render $text [lindex $args 0]]}
    set data {}
    foreach v [uplevel 1 {info vars}] {
        upvar 1 $v x
        if {[array exists x]} {dict set data $v [array get x]} elseif {[info exists x]} {dict set data $v $x}
    }
    return [render $text $data]
}

# ztcl::template partial NAME TEXT
proc ::ztcl::template::partial {name text} {
    variable partials
    set partials($name) [compile $text]
    return
}

# ztcl::template helper NAME ?COMMAND?
# COMMAND gets the arguments of the call, and a dict of the hash pairs
# as a last argument when the call has some. With no COMMAND, gives it.
# An empty COMMAND removes the helper.
proc ::ztcl::template::helper {name args} {
    variable helpers
    if {![llength $args]} {
        if {![info exists helpers($name)]} {Fail "no helper \"$name\""}
        return $helpers($name)
    }
    set cmd [lindex $args 0]
    if {$cmd eq ""} {unset -nocomplain helpers($name)} else {set helpers($name) $cmd}
    return
}

# The built-in helpers.
namespace eval ::ztcl::template::h {
    proc eq {a b} {expr {$a eq $b}}
    proc ne {a b} {expr {$a ne $b}}
    proc lt {a b} {expr {$a < $b}}
    proc gt {a b} {expr {$a > $b}}
    proc le {a b} {expr {$a <= $b}}
    proc ge {a b} {expr {$a >= $b}}
    proc not {a} {expr {![::ztcl::template::True $a]}}
    proc and {args} {foreach a $args {if {![::ztcl::template::True $a]} {return 0}}; return 1}
    proc or {args} {foreach a $args {if {[::ztcl::template::True $a]} {return 1}}; return 0}
    proc len {v} {llength $v}
    proc join {v {sep ", "}} {::join $v $sep}
    proc lookup {v key} {if {![catch {dict get $v $key} r]} {return $r}; return ""}
    proc default {v d} {expr {$v eq "" ? $d : $v}}
    proc format {f args} {::format $f {*}$args}
    proc add {a b} {expr {$a + $b}}
}
foreach ::ztcl::template::_h {eq ne lt gt le ge not and or len join lookup default format add} {
    set ::ztcl::template::helpers($::ztcl::template::_h) ::ztcl::template::h::$::ztcl::template::_h
}
unset ::ztcl::template::_h

package provide ztcl::template 1.0
