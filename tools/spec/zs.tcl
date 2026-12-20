# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The reader and the checker of the spec language (docs/dev/spec.md).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/spec/zs.tcl check spec/vm.zs [src/vm.zig]
#
# As a library: `source tools/spec/zs.tcl`, then `zs::load FILE` gives
# the list of the declarations.
#
# The reader has three parts. The lexer makes a list of tokens. The
# parser is a recursive descent over the tokens: one proc for each form
# of a declaration, of a statement, and of each level of the precedence
# of an expression. The checker walks each declaration with the set of
# the names in scope.
#
# The forms of the tree:
#
#   expression: {int N} {str S} {id NAME} {call NAME ARGS} {bin OP L R}
#               {not E} {neg E} {len E} {idx E K} {field E NAME}
#               {list ITEMS} {set ITEMS} {range A B} {all V C BODY}
#               {any V C BODY}
#   declaration: {const NAME VALUE HINTS} {table NAME TYPE HINTS}
#               {field NAME TYPE HINTS} {builtin NAME ARITY HINTS}
#               {def NAME PARAMS BODY HINTS} {instr NAME HINTS VALID STEP}
#               {rule NAME HINTS PREMISES}
#
# A hint is a pair: its key and its text. The statements of the
# sections are in the comments of `stmtValid` and `stmtStep`.

namespace eval zs {
    variable toks {}
    variable pos 0
    variable file ""
    # The keys of a hint.
    variable hintKeys {prose source new algorithm case}
    # The forms of the punctuation, the longest first.
    variable puncts {-> -- == != <= >= .. ++ ( ) [ ] \{ \} , : | + - * / % < > . =}
}

# ---- The lexer ----

proc zs::lex {text} {
    variable puncts
    set out {}
    set line 1
    set i 0
    set n [string length $text]
    while {$i < $n} {
        set ch [string index $text $i]
        if {$ch eq "\n"} {incr line; incr i; continue}
        if {[string is space $ch]} {incr i; continue}
        if {[string range $text $i [expr {$i + 1}]] eq ";;"} {
            set e [string first \n $text $i]
            set i [expr {$e < 0 ? $n : $e}]
            continue
        }
        if {[regexp {^[A-Za-z_][A-Za-z0-9_]*} [string range $text $i [expr {$i + 199}]] w]} {
            lappend out [list id $w $line]
            incr i [string length $w]
            continue
        }
        if {$ch eq "\$" && [regexp {^\$[A-Za-z_][A-Za-z0-9_]*} [string range $text $i [expr {$i + 199}]] w]} {
            lappend out [list fn [string range $w 1 end] $line]
            incr i [string length $w]
            continue
        }
        if {[regexp {^[0-9]+} [string range $text $i [expr {$i + 199}]] w]} {
            lappend out [list int $w $line]
            incr i [string length $w]
            continue
        }
        if {$ch eq "\""} {
            set s ""
            incr i
            while {$i < $n && [string index $text $i] ne "\""} {
                set c [string index $text $i]
                if {$c eq "\\"} {
                    incr i
                    set c [string index $text $i]
                    if {$c eq "n"} {set c \n}
                }
                if {$c eq "\n"} {incr line}
                append s $c
                incr i
            }
            if {$i >= $n} {error "line $line: a string has no end"}
            incr i
            lappend out [list str $s $line]
            continue
        }
        set found 0
        foreach p $puncts {
            if {[string range $text $i [expr {$i + [string length $p] - 1}]] eq $p} {
                lappend out [list p $p $line]
                incr i [string length $p]
                set found 1
                break
            }
        }
        if {!$found} {error "line $line: unknown character \"$ch\""}
    }
    lappend out [list eof "" $line]
    return $out
}

# ---- The tokens ----

proc zs::peek {{k 0}} {
    variable toks
    variable pos
    lindex $toks [expr {$pos + $k}]
}

proc zs::next {} {
    variable toks
    variable pos
    set t [lindex $toks $pos]
    incr pos
    return $t
}

proc zs::fail {msg} {
    variable file
    error "$file:[lindex [peek] 2]: $msg, at \"[lindex [peek] 1]\""
}

# True when the next token has this type and this text.
proc zs::is {type {text ""}} {
    set t [peek]
    expr {[lindex $t 0] eq $type && ($text eq "" || [lindex $t 1] eq $text)}
}

proc zs::isP {text} {is p $text}
proc zs::isKw {text} {is id $text}

proc zs::expect {type {text ""}} {
    if {![is $type $text]} {fail "need $type $text"}
    lindex [next] 1
}

proc zs::expectP {text} {expect p $text}

# ---- The parser: declarations ----

proc zs::parse {text {name ""}} {
    variable toks
    variable pos
    variable file $name
    set toks [lex $text]
    set pos 0
    set decls {}
    while {![is eof]} {lappend decls [decl]}
    return $decls
}

# hint(KEY "TEXT") ...
proc zs::hints {} {
    set out {}
    while {[isKw hint] && [lindex [peek 1] 1] eq "("} {
        next
        expectP (
        set k [expect id]
        set v ""
        if {[is str]} {set v [lindex [next] 1]}
        expectP )
        lappend out [list $k $v]
    }
    return $out
}

proc zs::decl {} {
    set kw [lindex [peek] 1]
    set line [lindex [peek] 2]
    switch -- $kw {
        const {
            next
            set name [expect id]
            expectP =
            set v [expect int]
            return [list const $name $v [hints] $line]
        }
        table - field {
            next
            set name [expect id]
            expectP :
            set type [typeExpr]
            return [list $kw $name $type [hints] $line]
        }
        builtin {
            next
            set name [expect fn]
            set params [params]
            expectP :
            typeExpr
            return [list builtin $name [llength $params] [hints] $line]
        }
        def {
            next
            set name [expect fn]
            set params [params]
            expectP :
            typeExpr
            expectP =
            set body [expr_]
            return [list def $name $params $body [hints] $line]
        }
        instr {
            next
            set name [expect id]
            set h [hints]
            set valid {}
            set step {}
            if {[isKw valid]} {next; set valid [block valid]}
            if {[isKw step]} {next; set step [block step]}
            return [list instr $name $h $valid $step $line]
        }
        rule {
            next
            set name [expect id]
            while {[isP /]} {next; append name / [expect id]}
            set h [hints]
            set prems {}
            while {[isP --]} {
                next
                set e [expr_]
                lappend prems [list prem $e [hints]]
            }
            return [list rule $name $h $prems $line]
        }
        default {fail "need a declaration"}
    }
}

# A type: a name, with * for a list. The checker reads no type yet.
proc zs::typeExpr {} {
    set t [expect id]
    while {[isP *]} {next; append t *}
    return $t
}

# (NAME, ...) or (TYPE, ...): the names of a def, or the count of a builtin.
proc zs::params {} {
    expectP (
    set out {}
    while {![isP )]} {
        set p [expect id]
        while {[isP *]} {next}
        lappend out $p
        if {[isP ,]} {next}
    }
    expectP )
    return $out
}

# The statements of a section, to the next declaration or section, or to
# a `}` of a block.
proc zs::block {kind} {
    set out {}
    while {1} {
        if {[is eof] || [isP \}]} break
        set kw [lindex [peek] 1]
        if {[is id] && $kw in {const table field builtin def instr rule valid step}} break
        if {$kind eq "valid"} {lappend out [stmtValid]} else {lappend out [stmtStep]}
    }
    return $out
}

proc zs::braced {kind} {
    expectP \{
    set b [block $kind]
    expectP \}
    return $b
}

# The statements of `valid`:
#   -- E                 {prem E HINTS}: a premise
#   when E { ... }       {when E BODY}
#   stack E -> E         {stack NEED PUSH}
#   keeps                {keeps}: the instruction leaves its values
#   target E             {target E}: the second successor
#   end                  {end}: no fall to the next instruction
#   mark reads E, E      {mark reads AT LISTS HINTS}
#   mark makes E, E      {mark makes AT LISTS HINTS}
#   mark check E         {mark check E HINTS}
#   mark keep            {mark keep}
proc zs::stmtValid {} {
    if {[isP --]} {
        next
        set e [expr_]
        return [list prem $e [hints]]
    }
    set kw [expect id]
    switch -- $kw {
        when {
            set e [expr_]
            return [list when $e [braced valid]]
        }
        stack {
            set need [expr_]
            expectP ->
            set push [expr_]
            return [list stack $need $push]
        }
        keeps - end {return [list $kw]}
        target {return [list target [expr_]]}
        mark {
            set k [expect id]
            switch -- $k {
                reads - makes {
                    set at [expr_]
                    expectP ,
                    set l [expr_]
                    return [list mark $k $at $l [hints]]
                }
                check {
                    set e [expr_]
                    return [list mark check $e [hints]]
                }
                keep {return [list mark keep]}
                default {fail "unknown mark form $k"}
            }
        }
        default {fail "unknown statement $kw of valid"}
    }
}

# The statements of `step`:
#   pop [V, ...]          {pop VARS}: the last name is the top
#   peek [V, ...]         {peek VARS}: as pop, and the values stay
#   popn E, V             {popn E V}: the top E values as a list
#   push E, ...           {push EXPRS}: in order, the last on top
#   replace_top E         {replace_top E}
#   let V = E             {let V E}
#   write E, E            {write SLOT E}
#   write_elem E, E, E    {write_elem SLOT KEY E}
#   assign E, E           {assign TABLE LIST}: the items to the slots
#   assign_from E, E, E   {assign_from TABLE LIST AT}
#   assign_pass E, E, E   {assign_pass TABLE LISTS PASS}
#   goto E                {goto E}
#   if E { } else { }     {if E THEN ELSE}
#   units E               {units E}
#   return E              {return E}
#   general "TEXT"        {general TEXT}: no reference step
proc zs::stmtStep {} {
    set kw [expect id]
    switch -- $kw {
        pop - peek {
            expectP \[
            set vs {}
            while {![isP \]]} {
                lappend vs [expect id]
                if {[isP ,]} {next}
            }
            expectP \]
            return [list $kw $vs]
        }
        popn {
            set e [expr_]
            expectP ,
            return [list popn $e [expect id]]
        }
        push {
            set es [list [expr_]]
            while {[isP ,]} {next; lappend es [expr_]}
            return [list push $es]
        }
        replace_top - goto - units - return {return [list $kw [expr_]]}
        let {
            set v [expect id]
            expectP =
            return [list let $v [expr_]]
        }
        write - assign {
            set s [expr_]
            expectP ,
            return [list $kw $s [expr_]]
        }
        write_elem - assign_from - assign_pass {
            set s [expr_]
            expectP ,
            set k [expr_]
            expectP ,
            return [list $kw $s $k [expr_]]
        }
        if {
            set e [expr_]
            set then [braced step]
            set else {}
            if {[isKw else]} {
                next
                set else [braced step]
            }
            return [list if $e $then $else]
        }
        general {return [list general [expect str]]}
        default {fail "unknown statement $kw of step"}
    }
}

# ---- The parser: expressions ----
#
# The levels, the loosest first: all/any, or, and, not, compare (== !=
# < <= > >= in), range (..), ++, + -, * / %, unary -, postfix ([K] .F),
# and the primaries.

proc zs::expr_ {} {
    if {([isKw all] || [isKw any]) && [lindex [peek 2] 1] eq "in"} {
        set q [lindex [next] 1]
        set v [expect id]
        expect id in
        set c [orExpr]
        expectP :
        set body [expr_]
        return [list $q $v $c $body]
    }
    orExpr
}

proc zs::orExpr {} {
    set l [andExpr]
    while {[isKw or]} {next; set l [list bin or $l [andExpr]]}
    return $l
}

proc zs::andExpr {} {
    set l [notExpr]
    while {[isKw and]} {
        next
        set l [list bin and $l [notExpr]]
    }
    return $l
}

proc zs::notExpr {} {
    if {[isKw not]} {next; return [list not [notExpr]]}
    cmpExpr
}

proc zs::cmpExpr {} {
    set l [rangeExpr]
    foreach op {== != <= >= < >} {
        if {[isP $op]} {
            next
            return [list bin $op $l [rangeExpr]]
        }
    }
    if {[isKw in]} {
        next
        return [list bin in $l [rangeExpr]]
    }
    return $l
}

proc zs::rangeExpr {} {
    set l [catExpr]
    if {[isP ..]} {
        next
        return [list range $l [catExpr]]
    }
    return $l
}

proc zs::catExpr {} {
    set l [addExpr]
    while {[isP ++]} {next; set l [list bin ++ $l [addExpr]]}
    return $l
}

proc zs::addExpr {} {
    set l [mulExpr]
    while {[isP +] || [isP -]} {
        set op [lindex [next] 1]
        set l [list bin $op $l [mulExpr]]
    }
    return $l
}

proc zs::mulExpr {} {
    set l [unExpr]
    while {[isP *] || [isP /] || [isP %]} {
        set op [lindex [next] 1]
        set l [list bin $op $l [unExpr]]
    }
    return $l
}

proc zs::unExpr {} {
    if {[isP -]} {next; return [list neg [unExpr]]}
    postExpr
}

proc zs::postExpr {} {
    set e [prim]
    while {1} {
        if {[isP \[]} {
            next
            set k [expr_]
            expectP \]
            set e [list idx $e $k]
        } elseif {[isP .] && [lindex [peek 1] 0] eq "id"} {
            next
            set e [list field $e [expect id]]
        } else break
    }
    return $e
}

proc zs::prim {} {
    set t [peek]
    switch -- [lindex $t 0] {
        int {next; return [list int [lindex $t 1]]}
        str {next; return [list str [lindex $t 1]]}
        fn {
            next
            set args [items ( )]
            return [list call [lindex $t 1] $args]
        }
        id {
            # A quantifier: its body goes to the end of the expression.
            if {[lindex $t 1] in {all any} && [lindex [peek 1] 0] eq "id" && [lindex [peek 2] 1] eq "in"} {
                return [expr_]
            }
            next
            return [list id [lindex $t 1]]
        }
        p {
            switch -- [lindex $t 1] {
                ( {
                    next
                    set e [expr_]
                    expectP )
                    return $e
                }
                | {
                    next
                    set e [expr_]
                    expectP |
                    return [list len $e]
                }
                \[ {return [list list [items \[ \]]]}
                \{ {return [list set [items \{ \}]]}
            }
        }
    }
    fail "need an expression"
}

# OPEN E, E, ... CLOSE
proc zs::items {open close} {
    expectP $open
    set out {}
    while {![isP $close]} {
        lappend out [expr_]
        if {[isP ,]} {next} elseif {![isP $close]} {fail "need , or $close"}
    }
    expectP $close
    return $out
}

# ---- The checker ----

namespace eval zs {
    # The names that each rule of an instruction can read: the operands,
    # the place, the count of instructions, and the depth before it.
    variable instrNames {a b c x pc d marks}
    # The names of the rules of a whole code: the results of `flow`.
    variable flowNames {depth reach marks}
    # The fields of the records of the tables.
    variable fields {op x a b c kind text words start end targets depth}
    variable errors {}
}

proc zs::err {msg} {
    variable errors
    lappend errors $msg
}

# Checks an expression. `scope` is the list of the names in scope.
proc zs::checkExpr {e scope where} {
    variable globals
    variable funcs
    variable fields
    switch -- [lindex $e 0] {
        int - str {}
        id {
            set n [lindex $e 1]
            if {$n ni $scope && ![dict exists $globals $n]} {err "$where: the name $n is not defined"}
        }
        call {
            lassign $e - f args
            if {![dict exists $funcs $f]} {
                err "$where: the function \$$f is not defined"
            } elseif {[dict get $funcs $f] != [llength $args]} {
                err "$where: \$$f has [dict get $funcs $f] parameters and gets [llength $args] arguments"
            }
            foreach a $args {checkExpr $a $scope $where}
        }
        bin {
            lassign $e - op l r
            checkExpr $l $scope $where
            checkExpr $r $scope $where
            checkOpNames $l $r $op $where
        }
        not - neg - len {checkExpr [lindex $e 1] $scope $where}
        idx {
            checkExpr [lindex $e 1] $scope $where
            checkExpr [lindex $e 2] $scope $where
        }
        field {
            checkExpr [lindex $e 1] $scope $where
            if {[lindex $e 2] ni $fields} {err "$where: no record has the field [lindex $e 2]"}
        }
        list - set {foreach a [lindex $e 1] {checkExpr $a $scope $where}}
        range {
            checkExpr [lindex $e 1] $scope $where
            checkExpr [lindex $e 2] $scope $where
        }
        all - any {
            lassign $e - v c body
            checkExpr $c $scope $where
            checkExpr $body [linsert $scope end $v] $where
        }
        default {err "$where: unknown expression form [lindex $e 0]"}
    }
}

# A compare of `.op` with a string, or `.op in {...}`: each string must
# be an instruction of the spec.
proc zs::checkOpNames {l r op where} {
    variable instrs
    if {[lindex $l 0] ne "field" || [lindex $l 2] ne "op"} return
    set names {}
    if {$op in {== !=} && [lindex $r 0] eq "str"} {set names [list [lindex $r 1]]}
    if {$op eq "in" && [lindex $r 0] eq "set"} {
        foreach s [lindex $r 1] {if {[lindex $s 0] eq "str"} {lappend names [lindex $s 1]}}
    }
    foreach n $names {
        if {$n ni $instrs} {err "$where: \"$n\" is no instruction"}
    }
}

proc zs::checkHints {hs where} {
    variable hintKeys
    foreach h $hs {
        if {[lindex $h 0] ni $hintKeys} {err "$where: unknown hint [lindex $h 0]"}
    }
}

# Checks the statements of `valid`. Gives the count of `stack` forms.
proc zs::checkValid {stmts scope where} {
    set stacks 0
    foreach s $stmts {
        switch -- [lindex $s 0] {
            prem {
                checkExpr [lindex $s 1] $scope $where
                checkHints [lindex $s 2] $where
            }
            when {
                checkExpr [lindex $s 1] $scope $where
                incr stacks [checkValid [lindex $s 2] $scope $where]
            }
            stack {
                checkExpr [lindex $s 1] $scope $where
                checkExpr [lindex $s 2] $scope $where
                incr stacks
            }
            target {checkExpr [lindex $s 1] $scope $where}
            mark {
                switch -- [lindex $s 1] {
                    reads - makes {
                        checkExpr [lindex $s 2] $scope $where
                        checkExpr [lindex $s 3] $scope $where
                    }
                    check {checkExpr [lindex $s 2] $scope $where}
                }
            }
        }
    }
    return $stacks
}

# Checks the statements of `step`, with the names that each one binds.
# Gives a list: the scope after the statements, and 1 when each path
# has `units`, `general`, or `goto` to a place with units.
proc zs::checkStep {stmts scope where} {
    set charged 0
    foreach s $stmts {
        switch -- [lindex $s 0] {
            pop - peek {lappend scope {*}[lindex $s 1]}
            popn {
                checkExpr [lindex $s 1] $scope $where
                lappend scope [lindex $s 2]
            }
            push {foreach e [lindex $s 1] {checkExpr $e $scope $where}}
            let {
                checkExpr [lindex $s 2] $scope $where
                lappend scope [lindex $s 1]
            }
            replace_top - goto - return {checkExpr [lindex $s 1] $scope $where}
            units {
                checkExpr [lindex $s 1] $scope $where
                set charged 1
            }
            general {set charged 1}
            write - assign {
                checkExpr [lindex $s 1] $scope $where
                checkExpr [lindex $s 2] $scope $where
            }
            write_elem - assign_from - assign_pass {
                foreach e [lrange $s 1 3] {checkExpr $e $scope $where}
            }
            if {
                checkExpr [lindex $s 1] $scope $where
                lassign [checkStep [lindex $s 2] $scope $where] - c1
                lassign [checkStep [lindex $s 3] $scope $where] - c2
                if {$c1 && $c2} {set charged 1}
            }
        }
    }
    list $scope $charged
}

# The names of `Op` of src/vm.zig, in order.
proc zs::opsOf {vmFile} {
    set f [open $vmFile]
    set text [read $f]
    close $f
    set at [string first "pub const Op = enum(u8) \{" $text]
    if {$at < 0} {error "$vmFile: no enum Op"}
    set end [string first "\n\};" $text $at]
    set body [string range $text $at $end]
    set out {}
    foreach line [split $body \n] {
        if {[regexp {^\s+([a-z_0-9]+),\s*$} $line - n]} {lappend out $n}
    }
    return $out
}

# Checks the declarations. Gives the list of the errors.
proc zs::check {decls {vmFile ""}} {
    variable globals {}
    variable funcs {}
    variable instrs {}
    variable errors {}
    variable instrNames
    variable flowNames
    # The names of the declarations.
    set seen {}
    foreach d $decls {
        set kind [lindex $d 0]
        set name [lindex $d 1]
        if {[dict exists $seen $kind/$name]} {err "line [lindex $d end]: $kind $name is defined twice"}
        dict set seen $kind/$name 1
        switch -- $kind {
            const - table - field {dict set globals $name $kind}
            builtin {dict set funcs $name [lindex $d 2]}
            def {dict set funcs $name [llength [lindex $d 2]]}
            instr {lappend instrs $name}
        }
    }
    foreach d $decls {
        set kind [lindex $d 0]
        set name [lindex $d 1]
        set where "line [lindex $d end] ($kind $name)"
        switch -- $kind {
            const - table - field - builtin {checkHints [lindex $d 3] $where}
            def {
                checkExpr [lindex $d 3] [lindex $d 2] $where
                checkHints [lindex $d 4] $where
            }
            instr {
                lassign $d - - hs valid step
                checkHints $hs $where
                if {![llength [lsearch -all -index 0 $hs prose]]} {err "$where: no prose hint"}
                if {![llength $valid]} {err "$where: no valid section"}
                if {![llength $step]} {err "$where: no step section"}
                if {[checkValid $valid $instrNames $where] == 0} {err "$where: no stack form"}
                lassign [checkStep $step $instrNames $where] - charged
                if {!$charged} {err "$where: a path of the step has no units"}
            }
            rule {
                lassign $d - - hs prems
                checkHints $hs $where
                if {![llength $prems] && ![llength [lsearch -all -index 0 $hs algorithm]]} {
                    err "$where: no premise and no algorithm"
                }
                foreach p $prems {checkExpr [lindex $p 1] $flowNames $where}
            }
        }
    }
    if {$vmFile ne ""} {
        set ops [opsOf $vmFile]
        foreach o $ops {if {$o ni $instrs} {err "$vmFile: the instruction $o has no rules in the spec"}}
        foreach o $instrs {if {$o ni $ops} {err "the spec has the instruction $o, which $vmFile does not have"}}
    }
    return $errors
}

# Reads and parses a file of the spec.
proc zs::load {path} {
    set f [open $path]
    set text [read $f]
    close $f
    parse $text $path
}

proc zs::main {argv} {
    lassign $argv cmd path vmFile
    if {$cmd ne "check" || $path eq ""} {
        puts stderr "usage: zs.tcl check FILE.zs ?src/vm.zig?"
        exit 2
    }
    set decls [load $path]
    set errs [check $decls $vmFile]
    foreach e $errs {puts stderr $e}
    set counts {}
    foreach d $decls {dict incr counts [lindex $d 0]}
    puts "[file tail $path]: [dict get $counts instr] instructions, [dict get $counts rule] code rules, [dict get $counts def] defs, [dict get $counts builtin] builtins, [llength $errs] errors"
    exit [expr {[llength $errs] > 0}]
}

if {[info exists argv0] && [file tail $argv0] eq "zs.tcl"} {zs::main $argv}
