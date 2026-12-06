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
# 3. Compile. The tree becomes the body of a plain Tcl proc that
#    appends to a string: constant text is a literal, a path is a
#    "dict get" of a local variable, and a block is an if or a foreach.
#    The proc has no parse and no eval at run time, so the bytecode
#    compiler and the JIT run it as any proc. The proc is made once for
#    each text, so a second render costs only the run of its proc.
#    "build" writes the same procs to a Tcl file, which needs only the
#    small runtime of src/lib/template-rt.tcl.
#
# Tcl values have no type: a dict and a list of an even length can be
# the same string. So the template says which one it reads: a path step
# reads a key of a dict, or with a number, an element of a list;
# {{#each x}} walks a list; and {{#each x as |value key|}} on a value
# that is a dict walks its keys only when the block has two parameters
# and the tag says "pairs": {{#each pairs x as |value key|}}. A value is
# false in {{#if}} when it is empty, 0, or false.

# The runtime: in ztcl a package of the program, in tclsh the file
# template-rt.tcl next to this file.
if {[catch {package require ztcl::template::rt 1.0}]} {
    source [file join [file dirname [info script]] template-rt.tcl]
}

namespace eval ::ztcl::template {
    variable count 0
    variable cache
    variable partials
    array set cache {}
    array set partials {}
    namespace export build compile render eval partial helper
    namespace ensemble create -subcommands {build compile render eval partial helper}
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

# The generator knows at each place of the template what the code can
# see, so a path compiles to a read of a local variable, not to a walk
# of a stack at run time. The state of one template:
#
# - env is a dict. "stack" is the list of the Tcl words of the
#   contexts, and its last element is "this". "params" maps each block
#   parameter to a Tcl word. "index" and "n" are the names of the
#   variables of the index and the count of the inner #each, or empty.
#   "key" is the Tcl word of the key of the inner #each pairs.
# - n counts the blocks, for the names of their variables.
# - ns is empty for a proc in memory, or the namespace of a built file.
# - useroot is 1 when the code reads @root or calls a partial.

namespace eval ::ztcl::template {
    variable esc {& &amp; < &lt; > &gt; {"} &quot; ' &#x27; ` &#x60; = &#x3D;}
    variable ns ""
}

# The Tcl code of the value of a path.
proc ::ztcl::template::PathCode {spec} {
    variable env
    variable useroot
    lassign $spec kind depth steps
    switch -- $kind {
        root {
            set useroot 1
            set src {$root}
        }
        data {
            set first [lindex $steps 0]
            set steps [lrange $steps 1 end]
            set i [dict get $env index]
            set src {{}}
            if {$first eq "key"} {
                set src [dict get $env key]
            } elseif {$i ne ""} {
                switch -- $first {
                    index {set src "\$$i"}
                    first {set src "\[expr {\$$i == 0}\]"}
                    last {set src "\[expr {\$$i == \$[dict get $env n] - 1}\]"}
                }
            }
        }
        ctx {
            set stack [dict get $env stack]
            if {$depth >= [llength $stack]} {return {{}}}
            set src [lindex $stack end-$depth]
            set first [lindex $steps 0]
            if {$depth == 0 && $first ne "" && [dict exists $env params $first]} {
                set src [dict get $env params $first]
                set steps [lrange $steps 1 end]
            }
        }
    }
    if {$src eq "{}" || ![llength $steps]} {return $src}
    foreach s $steps {
        if {[string is integer -strict $s]} {return "\[::ztcl::template::rt::Get $src [list $steps]\]"}
    }
    set keys [join [lmap s $steps {list $s}]]
    return "\[if {\[dict exists $src $keys\]} {dict get $src $keys}\]"
}

# The Tcl code of a word, as one command substitution or one literal.
proc ::ztcl::template::Code {w} {
    switch -- [lindex $w 0] {
        lit {return [list [lindex $w 1]]}
        path {return [PathCode [lindex $w 1]]}
        sub {return [Call [lindex $w 1]]}
        hash {Fail "a hash pair is only for a helper"}
    }
}

# The word that reads the command of a helper.
proc ::ztcl::template::HelperRef {name} {
    if {[regexp {^[\w.-]+$} $name]} {return "\$::ztcl::template::rt::helpers($name)"}
    return "\[set [list ::ztcl::template::rt::helpers($name)]\]"
}

# The code of an expression: a helper call when the first word names
# a helper or has arguments, else a path. A helper that exists when the
# template compiles is a direct call of its command.
proc ::ztcl::template::Call {words} {
    variable env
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
        set known [info exists ::ztcl::template::rt::helpers($name)]
        if {[llength $args] || [llength $hash]} {
            if {$known} {
                set h [expr {[llength $hash] ? " \[list [join $hash]\]" : ""}]
                return "\[{*}[HelperRef $name] [join $args]$h\]"
            }
            set h [expr {[llength $hash] ? "\[list [join $hash]\]" : "{}"}]
            return "\[::ztcl::template::rt::Helper [list $name] $h [join $args]\]"
        }
        if {$known && ![dict exists $env params $name]} {return "\[{*}[HelperRef $name]\]"}
        return [PathCode [lindex $head 1]]
    }
    if {[llength $args] || [llength $hash]} {Fail "only a helper takes arguments"}
    return [Code $head]
}

# The code of a list of nodes. Text and values that follow each other
# go in one append.
proc ::ztcl::template::Gen {nodes} {
    variable env
    variable esc
    variable ns
    variable useroot
    set code ""
    set words {}
    foreach node $nodes {
        switch -- [lindex $node 0] {
            text {lappend words [list [lindex $node 1]]}
            expr {
                set e [Call [lindex $node 2]]
                if {[lindex $node 1]} {set e "\[string map [list $esc] $e\]"}
                lappend words $e
            }
            partial {
                set pw [lindex $node 1]
                set name [lindex $pw 0]
                if {[lindex $name 0] eq "lit"} {set name [lindex $name 1]} else {set name [join [lindex $name 1 2] .]}
                set c [lindex [dict get $env stack] end]
                if {[llength $pw] > 1} {set c [Code [lindex $pw 1]]}
                set useroot 1
                if {$ns eq ""} {
                    lappend words "\[::ztcl::template::Partial [list $name] $c \$root\]"
                } else {
                    lappend words "\[[list ${ns}::$name] $c \$root\]"
                }
            }
            block {
                if {[llength $words]} {append code "append out [join $words]\n"; set words {}}
                append code [Block {*}[lrange $node 1 end]]
            }
        }
    }
    if {[llength $words]} {append code "append out [join $words]\n"}
    return $code
}

proc ::ztcl::template::Block {name words body inv} {
    variable n
    variable env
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
    set outer $env
    set b "\$_b$k"
    set t "$b ne \"\" && $b ne \"0\" && $b ne \"false\""
    switch -- $name {
        if - unless - ^ {
            set yes [Gen $body]
            set no [Gen $inv]
            if {$name ne "if"} {set t "!($t)"}
            return "set _b$k $v\nif {$t} {\n$yes}[Else $no]\n"
        }
        with {
            dict lappend env stack $b
            if {[llength $params]} {dict set env params [lindex $params 0] $b}
            set yes [Gen $body]
            set env $outer
            set no [Gen $inv]
            return "set _b$k $v\nif {$t} {\n$yes}[Else $no]\n"
        }
        each {
            dict lappend env stack "\$_v$k"
            dict set env index _i$k
            dict set env n _n$k
            set p1 [lindex $params 0]
            set p2 [lindex $params 1]
            if {$p1 ne ""} {dict set env params $p1 "\$_v$k"}
            if {$pairs} {
                dict set env key "\$_k$k"
                if {$p2 ne ""} {dict set env params $p2 "\$_k$k"}
                set loop "foreach {_k$k _v$k} $b"
                set count "\[dict size $b\]"
            } else {
                if {$p2 ne ""} {dict set env params $p2 "\$_i$k"}
                set loop "foreach _v$k $b"
                set count "\[llength $b\]"
            }
            set yes [Gen $body]
            set env $outer
            set no [Gen $inv]
            set code "set _b$k $v\nset _n$k $count\nset _i$k 0\n$loop {\n${yes}incr _i$k\n}\n"
            if {$no ne ""} {append code "if {\$_n$k == 0} {\n$no}\n"}
            return $code
        }
        default {
            Gen $body
            Gen $inv
            Fail "no block helper \"$name\": the blocks are if, unless, each, and with"
        }
    }
}

proc ::ztcl::template::Else {code} {
    if {$code eq ""} {return ""}
    return " else {\n$code}"
}

# The body of the proc of a template. The proc takes the data, and the
# data of @root as an optional second argument.
proc ::ztcl::template::Body {text} {
    variable env [dict create stack {{$data}} params {} index {} n {} key {{}}]
    variable n 0
    variable useroot 0
    set code [Gen [Parse [Scan $text]]]
    set pre ""
    if {$useroot} {set pre "if {\[llength \$args\]} {set root \[lindex \$args 0\]} else {set root \$data}\n"}
    return "${pre}set out {}\n${code}return \$out"
}

# ---- Run --------------------------------------------------------------

proc ::ztcl::template::Partial {name data root} {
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
    variable ns ""
    if {[info exists cache($text)]} {return $cache($text)}
    set body [Body $text]
    set name ::ztcl::template::t[incr count]
    proc $name {data args} $body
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
    if {[llength $args] > 1} {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::template helper name ?command?\""}
    return [::ztcl::template::rt::helper $name {*}$args]
}

# ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? NAME TEXT ?NAME TEXT ...?
# ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? FOLDER
# Gives the text of a Tcl file with a proc NS::NAME for each template,
# or writes it to FILE. A FOLDER gives a template for each file NAME.hbs.
proc ::ztcl::template::build {args} {
    variable ns "::tpl"
    set usage "wrong # args: should be \"ztcl::template build ?-namespace ns? ?-standalone? ?-o file? name text ?name text ...?\""
    set file ""
    set standalone 0
    while {[llength $args] && [string match -* [lindex $args 0]]} {
        set args [lassign $args opt]
        switch -- $opt {
            -namespace - -o {
                if {![llength $args]} {return -code error -errorcode {TCL WRONGARGS} $usage}
                set args [lassign $args val]
                if {$opt eq "-o"} {set file $val} else {set ns ::[string trim $val :]}
            }
            -standalone {set standalone 1}
            -- break
            default {Fail "bad option \"$opt\": must be -namespace, -o, or -standalone"}
        }
    }
    if {[llength $args] == 1} {
        set dir [lindex $args 0]
        set args {}
        foreach f [lsort [glob -nocomplain -directory $dir -types f *.hbs]] {
            set ch [open $f r]
            lappend args [file rootname [file tail $f]] [read $ch]
            close $ch
        }
        if {![llength $args]} {Fail "no file *.hbs in \"$dir\""}
    } elseif {![llength $args] || [llength $args] % 2} {
        return -code error -errorcode {TCL WRONGARGS} $usage
    }
    set out "# The procs of templates, from ztcl::template build. A new build\n# replaces this file.\n"
    if {$standalone} {
        append out "if {!\[namespace exists ::ztcl::template::rt\]} {$::ztcl::template::rt::script}\n"
    } else {
        append out "package require ztcl::template::rt 1.0\n"
    }
    append out "namespace eval [list $ns] {}\n"
    foreach {name text} $args {
        if {[catch {Body $text} body]} {Fail "template \"$name\": $body"}
        append out "\nproc [list ${ns}::$name] {data args} [list \n$body\n]\n"
    }
    if {$file eq ""} {return $out}
    set ch [open $file w]
    puts -nonewline $ch $out
    close $ch
    return
}

package provide ztcl::template 1.0
