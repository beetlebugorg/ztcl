;; The bytecode of ztcl: one validation rule and one step rule for each
;; instruction of `Op` (src/vm.zig).
;;
;; Copyright (c) 2026 Jeremy Collins
;; SPDX-License-Identifier: BSD-2-Clause
;;
;; The language of this file is in docs/dev/spec.md. tools/spec/zs.tcl
;; reads and checks it. The validation rules are the rules of the
;; verifier of the JIT (src/jit/verify.zig), with the rules that it does
;; not check yet marked `hint(new "...")`. The step rules follow the
;; functions `op*` of src/vm.zig and the loop `exec`.

;; ---- The limits of a Code (src/jit/verify.zig) ----

const max_ins = 32768
const max_slots = 2048
const max_stack = 2048
const max_items = 65536
const max_lists = 64      hint(source "vm.max_lists")
const max_indexes = 16    hint(source "vm.max_indexes")
const max_lset = 8        hint(source "vm.max_lset")
const max_append = 8
const max_lappend_items = 16

;; ---- The fields of a Code (vm.Code) ----

table ins : instruction    hint(prose "the instructions")
table lits : literal       hint(prose "the literals")
table sites : site         hint(prose "the command sites")
table words : opaque       hint(prose "the words of the general path")
table nodes : opaque       hint(prose "the expression nodes of the general path")
table tables : nat*        hint(prose "the tables of numbers")
table ranges : range       hint(prose "the ranges of commands and loop bodies")
table names : text         hint(prose "the names of the slots")
table hints : nat          hint(prose "the search hints of the slots of named code")
field params : nat         hint(prose "the count of parameters")
field max_stack_of : nat   hint(prose "the stack size of the code")
field named : bool         hint(prose "true for a script outside a proc body")

;; ---- The enumerations of expr.zig ----

builtin $is_binop(nat) : bool         hint(prose "%1 is an operator of `expr.BinOp`")
builtin $is_compare(nat) : bool       hint(prose "%1 is a compare operator: <, >, <=, >=, ==, or !=")
builtin $is_unop(nat) : bool          hint(prose "%1 is an operator of `expr.UnOp`")
builtin $is_func(nat) : bool          hint(prose "%1 is a function of `expr.Func`")
builtin $func_arity_ok(nat, nat) : bool hint(prose "the function %1 of `expr.Func` accepts %2 arguments")
builtin $is_op(nat) : bool            hint(prose "%1 is an opcode of `Op`")

;; ---- Functions of the validator ----

def $slot_ok(s) : bool = s < |names|
  hint(prose "%1 is a slot")

def $int_lit(k) : bool = k < |lits| and lits[k].kind == "int"
  hint(prose "%1 is a literal with an integer")

def $str_lit(k) : bool = k < |lits| and lits[k].kind == "str"
  hint(prose "%1 is a literal with a string")

def $literal_word(site, k) : bool = k < |sites[site].words| and sites[site].words[k] == "lit"
  hint(prose "word %2 of site %1 is a literal")

def $cold_block(t, g) : bool = t < |ins| and ins[t].op == "eval_cmd" and ins[t].x == 1 and ins[t].b == g
  hint(prose "the instruction at %1 is the cold block of the guard at %2: an `eval_cmd` with `x` 1 and `b` %2")

;; The groups of a table of `foreach_next_lists`: from place `at`, `k`
;; groups, each a count of variables and their slots, to the end.
def $groups(t, at, k) : bool =
  (k == 0 and at == |t|)
  or (k > 0 and at < |t| and t[at] > 0 and t[at] <= |t| - at - 1
      and (all s in $slice(t, at + 1, at + 1 + t[at]) : $slot_ok(s))
      and $groups(t, at + 1 + t[at], k - 1))
  hint(prose "the table %1 has, from place %2, %3 groups of a count of variables and their slots, and no more")

def $lists_of(t) : nat = t[0]
  hint(prose "the count of lists of table %1")

def $lists_ok(t) : bool = |t| > 0 and t[0] >= 2 and t[0] <= max_lists and $groups(t, 1, t[0])
  hint(prose "%1 is a table of `foreach_next_lists`: 2 to `max_lists` groups")

;; A table of `strSwitch`: 2m pairs of a hash and a test + 1, then the
;; count of tests, with m a power of 2. One pair at least is empty, so
;; the search ends.
def $switch_table_ok(t, at) : bool =
  |t| >= 3 and |t| % 2 == 1 and $pow2(|t| / 2)
  and t[|t| - 1] >= 1 and at + t[|t| - 1] < |ins|
  and (all k in 0 .. t[|t| - 1] : ins[at + k].op == "str_eq_jump" and $str_lit(ins[at + k].a))
  and (all p in 0 .. |t| / 2 : t[2 * p + 1] <= t[|t| - 1])
  and (any p in 0 .. |t| / 2 : t[2 * p + 1] == 0)
  hint(prose "%1 is the table of a chain of tests from %2: each skip of the table goes to a test of the chain or past it, and the hash search ends")

builtin $pow2(nat) : bool       hint(prose "%1 is a power of 2")
builtin $slice(list, nat, nat) : list hint(prose "the items of %1 from place %2 to the place before %3")

;; ---- The marks of foreach (src/jit/verify.zig) ----
;; A mark is a pair: the stack place of the list of a loop, and the
;; count of lists (0 for `foreach_init`). `marks` is the list of the
;; marks at an instruction, in increasing order of place.

builtin $below(list, nat) : list  hint(prose "the marks of %1 with a place below %2 - 1")
builtin $last(list) : list        hint(prose "the last item of %1")
builtin $second_last(list) : list hint(prose "the item before the last of %1")

;; ---- The instructions ----

instr push
  hint(prose "Pushes literal *a*.")
  hint(source "opPush")
  valid
    -- a < |lits|
    stack 0 -> 1
  step
    push lits[a].text
    units 0

instr push_empty
  hint(prose "Pushes the empty string.")
  valid
    stack 0 -> 1
  step
    push ""
    units 0

instr pop
  hint(prose "Drops the top of the stack.")
  valid
    stack 1 -> 0
  step
    pop [v]
    units 0

instr load
  hint(prose "Pushes the value of slot *a*. With *x* 1 the read is a peek of a list that the cell owns.")
  hint(source "opLoad")
  valid
    -- $slot_ok(a) and x <= 1
    stack 0 -> 1
  step
    push $read(a)
    units 0

instr store
  hint(prose "Writes the top of the stack to slot *a*. The value stays.")
  valid
    -- $slot_ok(a)
    stack 1 -> 1
    keeps
  step
    peek [v]
    write a, v
    units 0

instr store_pop
  hint(prose "Writes the top of the stack to slot *a* and drops it.")
  valid
    -- $slot_ok(a)
    stack 1 -> 0
  step
    pop [v]
    write a, v
    units 0

instr access
  hint(prose "Runs the read form *x* (`Access`) on the top values of the stack.")
  hint(source "exec .access")
  valid
    when x in {0, 2, 6} { stack 1 -> 1 }
    when x in {1, 3, 4, 5} { stack 2 -> 1 }
    when x == 7 { stack 3 -> 1 }
    when x == 8 {
      -- pc + 1 < |ins| and ins[pc + 1].op == "lassign_drop"
         hint(new "opLrangeAssign reads the table of the next instruction and steps over it; only a debug assert checks its opcode")
      stack 3 -> 1
    }
    -- x <= 8
  step
    if x == 0 { pop [l] push $llength(l) }
    if x == 1 { pop [l, k] push $lindex(l, k) }
    if x == 2 { pop [s] push $string_length(s) }
    if x == 3 { pop [s, k] push $string_index(s, k) }
    if x == 4 { pop [dv, k] push $dict_get(dv, k) }
    if x == 5 { pop [dv, k] push $dict_exists(dv, k) }
    if x == 6 { pop [dv] push $dict_size(dv) }
    if x == 7 { pop [l, f, t] push $lrange(l, f, t) }
    if x == 8 {
      pop [l, f, t]
      let r = $lrange(l, f, t)
      let tb = tables[ins[pc + 1].a]
      if |tb| <= 8 {
        assign tb, r
        goto pc + 2
      } else {
        push r
      }
    }
    units 0

instr guard
  hint(prose "Goes to the cold block at *a* when a core command changed. Else uses one compute unit.")
  hint(source "opGuard")
  valid
    -- $cold_block(a, pc)
    stack 0 -> 0
    target a
  step
    if $epoch_changed() { goto a units 0 } else { units 1 }

instr step
  hint(prose "Uses one compute unit. A loop pass runs this.")
  valid
    stack 0 -> 0
  step
    units 1

instr jump
  hint(prose "Goes to *a*.")
  valid
    -- a < |ins|
    stack 0 -> 0
    target a
    end
  step
    goto a
    units 0

instr jump_false
  hint(prose "Pops a condition and goes to *a* when it is false.")
  valid
    -- a < |ins|
    stack 1 -> 0
    target a
  step
    pop [v]
    if not $truthy(v) { goto a }
    units 0

instr jump_true
  hint(prose "Pops a condition and goes to *a* when it is true.")
  valid
    -- a < |ins|
    stack 1 -> 0
    target a
  step
    pop [v]
    if $truthy(v) { goto a }
    units 0

instr to_bool
  hint(prose "Replaces the top of the stack with 0 or 1.")
  valid
    stack 1 -> 1
  step
    pop [v]
    push $bool01(v)
    units 0

instr invoke
  hint(prose "Calls command site *a* with the top *b* values as its words.")
  hint(source "opInvoke")
  valid
    -- a < |sites| and b >= 1
    stack b -> 1
  step
    units 1
    general "the command of site *a* runs with the words, and its result replaces them"

instr eval_cmd
  hint(prose "Runs command site *a* on the general path. With *x* 1 it is the cold block of the guard at *b*.")
  valid
    -- a < |sites| and x <= 1
    when x == 1 {
      -- b < |ins| and (ins[b].op == "guard" or (ins[b].op == "guard_n" and ins[b].x == 1))
    }
    stack 0 -> 1
  step
    units 1
    general "the command of site *a* runs on the general path, and its result goes on the stack"

instr word
  hint(prose "Evaluates word *a* on the general path.")
  valid
    -- a < |words|
    stack 0 -> 1
  step
    units 0
    general "the substitutions of word *a* run, and the value goes on the stack"

instr node
  hint(prose "Evaluates expression node *a* on the general path.")
  valid
    -- a < |nodes|
    stack 0 -> 1
  step
    units 0
    general "the expression of node *a* runs, and the value goes on the stack"

instr concat
  hint(prose "Replaces the top *a* values with their joined string.")
  valid
    -- a >= 1
    stack a -> 1
  step
    popn a, vs
    push $join(vs)
    units 0

instr binary
  hint(prose "Replaces the top two values with the result of operator *x*.")
  hint(source "opBinary")
  valid
    -- $is_binop(x)
    stack 2 -> 1
  step
    pop [v1, v2]
    push $binop(x, v1, v2)
    units 0

instr unary
  hint(prose "Replaces the top of the stack with the result of operator *x*.")
  valid
    -- $is_unop(x)
    stack 1 -> 1
  step
    pop [v]
    push $unop(x, v)
    units 0

instr number_form
  hint(prose "Makes the result of `expr`: a numeric string becomes a number.")
  valid
    stack 1 -> 1
  step
    pop [v]
    push $number_form(v)
    units 0

instr incr
  hint(prose "Adds the signed number *b* to slot *a* and pushes the sum.")
  hint(source "incrBy")
  valid
    -- $slot_ok(a)
    stack 0 -> 1
  step
    let v = $incr($read_or(a, "0"), $signed32(b))
    write a, v
    push v
    units 0

instr incr_value
  hint(prose "Adds the top of the stack to slot *a*. The sum replaces the top.")
  valid
    -- $slot_ok(a)
    stack 1 -> 1
  step
    pop [n]
    let v = $incr($read_or(a, "0"), n)
    write a, v
    push v
    units 0

instr lappend
  hint(prose "Appends the top of the stack to the list in slot *a*. The new list replaces the top.")
  valid
    -- $slot_ok(a)
    stack 1 -> 1
  step
    pop [v]
    let l = $list_append($read_or(a, ""), [v])
    write a, l
    push l
    units 0

instr lappend_items
  hint(prose "Appends the top *x* values, or with *x* 0 each item of the list at the top, to the list in slot *a*.")
  valid
    -- $slot_ok(a) and x <= max_lappend_items
    when x == 0 { stack 1 -> 1 }
    when x > 0 { stack x -> 1 }
  step
    if x == 0 {
      pop [items]
      let l = $list_append($read_or(a, ""), $items(items))
      write a, l
      push l
    } else {
      popn x, vs
      let l = $list_append($read_or(a, ""), vs)
      write a, l
      push l
    }
    units 0

instr ret
  hint(prose "Ends the proc with the top of the stack.")
  valid
    stack 1 -> 1
    keeps
    end
  step
    peek [v]
    return v
    units 0

instr foreach_init
  hint(prose "Makes the top of the stack a list and pushes the index 0. With *b* not 0 the list is the pairs of a dict.")
  hint(source "opForeachInit")
  valid
    stack 1 -> 2
    mark makes d - 1, 0
  step
    pop [l]
    if b != 0 { push $dict_pairs(l) } else { push $list_of(l) }
    push "0"
    units 0

instr foreach_next
  hint(prose "Writes the next values of the loop to the slots of table *a*, or goes to *b* at the end of the list.")
  hint(source "foreachAdvance")
  valid
    -- a < |tables| and b < |ins| and x <= 2
    -- |tables[a]| > 0 and all s in tables[a] : $slot_ok(s)
    stack 2 -> 2
    keeps
    target b
    mark reads d - 2, 0
      hint(prose "the list and the index of a `foreach_init` are the top two values")
  step
    peek [l, k]
    if $int(k) >= $llength(l) {
      goto b
      units 0
    } else {
      units 1
      assign_from tables[a], l, $int(k)
      replace_top $int(k) + |tables[a]|
    }

instr incr_drop
  hint(prose "`incr`, with no result on the stack.")
  valid
    -- $slot_ok(a)
    stack 0 -> 0
  step
    write a, $incr($read_or(a, "0"), $signed32(b))
    units 0

instr bin_vv
  hint(prose "Pushes operator *x* of slot *a* and slot *b*.")
  hint(source "opBinVv")
  valid
    -- $slot_ok(a) and $slot_ok(b) and $is_binop(x)
    stack 0 -> 1
  step
    push $binop(x, $read(a), $read(b))
    units 0

instr bin_vi
  hint(prose "Pushes operator *x* of slot *a* and the integer literal *b*.")
  valid
    -- $slot_ok(a) and $int_lit(b) and $is_binop(x)
    stack 0 -> 1
  step
    push $binop(x, $read(a), lits[b].text)
    units 0

instr jf_vv
  hint(prose "Goes to *c* when compare *x* of slot *a* and slot *b* is false.")
  valid
    -- $slot_ok(a) and $slot_ok(b) and c < |ins| and $is_compare(x)
    stack 0 -> 0
    target c
  step
    if not $truthy($binop(x, $read(a), $read(b))) { goto c }
    units 0

instr jf_vi
  hint(prose "Goes to *c* when compare *x* of slot *a* and literal *b* is false.")
  valid
    -- $slot_ok(a) and $int_lit(b) and c < |ins| and $is_compare(x)
    stack 0 -> 0
    target c
  step
    if not $truthy($binop(x, $read(a), lits[b].text)) { goto c }
    units 0

instr dict_update
  hint(prose "`dict incr` (*x* 0) or `dict set` (*x* 1) on slot *a*, for command site *b*. The key, and the value of `dict set`, are on the stack.")
  valid
    -- $slot_ok(a) and b < |sites| and x <= 1 and not named
    -- $literal_word(b, 0) and $literal_word(b, 1) and $literal_word(b, 2)
    stack 1 + x -> 1
  step
    general "the `dict` command of site *b* runs on slot *a* with the values"

instr dict_update_drop
  hint(prose "`dict_update` with no result.")
  valid
    -- $slot_ok(a) and b < |sites| and x <= 1 and not named
    -- $literal_word(b, 0) and $literal_word(b, 1) and $literal_word(b, 2)
    stack 1 + x -> 0
  step
    general "the `dict` command of site *b* runs on slot *a* with the values"

instr append
  hint(prose "Appends the top *b* values to the string in slot *a*. The new string replaces them.")
  valid
    -- $slot_ok(a) and b >= 1 and b <= max_append
    stack b -> 1
  step
    popn b, vs
    let s = $join([$read_or(a, "")] ++ vs)
    write a, s
    push s
    units 0

instr str_eq_jump
  hint(prose "Goes to *b* when the string form of the top of the stack equals literal *a*, or with *x* 1 matches it as a glob pattern. The value stays. With *x* 2 the test is the head of a chain with table *c*.")
  hint(source "opStrEqJump, strSwitch")
  valid
    -- $str_lit(a) and b < |ins|
    -- x <= 2
       hint(new "the verifier does not check x")
    when x == 2 {
      -- c < |tables| and $switch_table_ok(tables[c], pc)
         hint(new "strSwitch reads table c and skips the count that it gives")
    }
    stack 1 -> 1
    keeps
    target b
  step
    peek [v]
    if x == 1 {
      if $glob(lits[a].text, v) { goto b }
    } else {
      if $streq(v, lits[a].text) { goto b }
    }
    units 0

instr lassign
  hint(prose "Writes the items of the list at the top to the slots of table *a*. The list of the items left replaces the top.")
  valid
    -- a < |tables| and |tables[a]| > 0 and all s in tables[a] : $slot_ok(s)
    stack 1 -> 1
  step
    pop [l]
    assign tables[a], l
    push $list_tail(l, |tables[a]|)
    units 0

instr lassign_drop
  hint(prose "`lassign` with no result.")
  valid
    -- a < |tables| and |tables[a]| > 0 and all s in tables[a] : $slot_ok(s)
    stack 1 -> 0
  step
    pop [l]
    assign tables[a], l
    units 0

instr lset
  hint(prose "`lset` on slot *a* with *x* + 1 index words and the value on the stack, for command site *b*.")
  valid
    -- $slot_ok(a) and b < |sites| and x < max_lset and not named
    -- $literal_word(b, 0) and $literal_word(b, 1)
    stack 2 + x -> 1
  step
    general "the `lset` command of site *b* runs on slot *a*"

instr lset_drop
  hint(prose "`lset` with no result.")
  valid
    -- $slot_ok(a) and b < |sites| and x < max_lset and not named
    -- $literal_word(b, 0) and $literal_word(b, 1)
    stack 2 + x -> 0
  step
    general "the `lset` command of site *b* runs on slot *a*"

instr lsplice
  hint(prose "`set x [lreplace $x ...]` or `set x [linsert $x ...]` on slot *a*: site *b* is the inner command and site *c* the `set`.")
  valid
    -- $slot_ok(a) and b < |sites| and c < |sites| and not named
    stack 0 -> 1
  step
    general "the commands of sites *b* and *c* run on slot *a*"

instr lsplice_drop
  hint(prose "`lsplice` with no result.")
  valid
    -- $slot_ok(a) and b < |sites| and c < |sites| and not named
    stack 0 -> 0
  step
    general "the commands of sites *b* and *c* run on slot *a*"

instr list_shimmer
  hint(prose "Before a list read of slot *a*: a plain cell with text that is a list gets the list. No change of a value.")
  valid
    -- $slot_ok(a) and not named
    stack 0 -> 0
  step
    units 0

instr lmap_add
  hint(prose "Pops a value and appends it to the list of `lmap` below the loop state.")
  hint(source "opLmapAdd")
  valid
    stack 4 -> 3
    mark check |marks| > 0 and $last(marks)[0] == d - 3
      hint(prose "the loop state is under the top")
    mark check |marks| < 2 or $second_last(marks)[0] + 1 < d - 4
      hint(prose "the written place is no part of an outer loop state")
    mark keep
  step
    pop [acc, l, k, v]
    push $list_append(acc, [v]), l, k
    units 0

instr store_elem
  hint(prose "`set name(index) value` on the array in slot *a*: the value replaces the index and the value.")
  valid
    -- $slot_ok(a)
    stack 2 -> 1
  step
    pop [k, v]
    write_elem a, k, v
    push v
    units 0

instr load_elem
  hint(prose "`$name(index)` of the array in slot *a*: the element replaces the index.")
  valid
    -- $slot_ok(a)
    stack 1 -> 1
  step
    pop [k]
    push $read_elem(a, k)
    units 0

instr probe
  hint(prose "Runs the probes of line *a*. Uses no compute unit and changes no value.")
  valid
    stack 0 -> 0
  step
    units 0

instr var_exists
  hint(prose "`info exists name` of slot *a*: pushes 1 when the variable is there, else 0.")
  hint(source "opVarExists")
  valid
    -- $slot_ok(a)
    -- not named
       hint(new "opVarExists reads the frame slot a also in named code, where a is no frame slot")
    stack 0 -> 1
  step
    push $exists01(a)
    units 0

instr global_link
  hint(prose "`global name` in a proc body: makes slot *a* a link to the global variable of its name. *b* is a cache of the lookup.")
  valid
    -- $slot_ok(a) and not named
    stack 0 -> 0
  step
    general "slot *a* becomes a link to the global variable with the name of slot *a*"

instr mathfunc
  hint(prose "The built-in function *x* of `expr` on the top *a* values.")
  hint(source "opMathFunc, expr.applyFunc")
  valid
    -- a >= 1 and $is_func(x)
    -- $func_arity_ok(x, a)
       hint(new "applyFunc writes the converted arguments to a buffer of 3 values; the verifier does not check the count")
    stack a -> 1
  step
    popn a, vs
    push $mathfunc(x, vs)
    units 0

instr foreach_init_lists
  hint(prose "`foreach` and `lmap` with *a* lists: pops them and pushes the list of the lists and the pass 0.")
  valid
    -- a >= 2 and a <= max_lists
    stack a -> 2
    mark makes d - a, a
  step
    popn a, vs
    push $lists_of_values(vs), "0"
    units 0

instr foreach_next_lists
  hint(prose "Writes the values of the next pass to the slots of table *a*, or goes to *b* when each list is at its end.")
  hint(source "foreachNextLists")
  valid
    -- a < |tables| and b < |ins| and x <= 1
    -- $lists_ok(tables[a])
    stack 2 -> 2
    keeps
    target b
    mark reads d - 2, $lists_of(tables[a])
  step
    peek [ls, k]
    if not $pass_left(tables[a], ls, $int(k)) {
      goto b
      units 0
    } else {
      units 1
      assign_pass tables[a], ls, $int(k)
      replace_top $int(k) + 1
    }

instr lindex_multi
  hint(prose "`lindex` with *a* indexes: pops the list and the indexes and pushes the item.")
  valid
    -- a >= 2 and a <= max_indexes
    stack a + 1 -> 1
  step
    popn a + 1, vs
    push $lindex_path(vs)
    units 0

instr lindex_slots
  hint(prose "`lindex` of a slot with indexes that are slots or literals, from table *a*. Pushes the item.")
  valid
    -- a < |tables| and |tables[a]| >= 3 and |tables[a]| <= max_indexes + 1
    -- $slot_ok(tables[a][0])
    -- all e in $slice(tables[a], 1, |tables[a]|) : ($is_lit_entry(e) and $lit_entry(e) < |lits|) or (not $is_lit_entry(e) and $slot_ok(e))
    stack 0 -> 1
  step
    push $lindex_path($table_values(tables[a]))
    units 0

instr guard_n
  hint(prose "The first of *b* checks in a row. When the checks pass, uses *b* compute units and goes to *pc* + *b*. Else it runs the first check alone.")
  hint(source "checksPass, firstCheck")
  valid
    -- b >= 2 and x <= 1 and b < |ins| - pc
    -- all k in pc + 1 .. pc + b : ins[k].op in {"step", "guard"}
    when x == 1 {
      -- $cold_block(a, pc)
      target a
    }
    stack 0 -> 0
  step
    if x == 1 and $epoch_changed() {
      goto a
      units 0
    } else {
      units b
      goto pc + b
    }

builtin $is_lit_entry(nat) : bool   hint(prose "%1 has `lit_bit` set")
builtin $lit_entry(nat) : nat       hint(prose "%1 without `lit_bit`")

;; ---- The builtins of the step rules ----
;; The reference stepper (tools/spec/step.tcl) gives each one with a
;; command of Tcl. A builtin can end the step with an error.

builtin $read(nat) : value            hint(prose "the value of slot %1; an error when the variable is not set")
builtin $read_or(nat, value) : value  hint(prose "the value of slot %1, or %2 when the variable is not set")
builtin $exists01(nat) : value        hint(prose "1 when slot %1 has a variable, else 0")
builtin $read_elem(nat, value) : value hint(prose "element %2 of the array of slot %1")
builtin $truthy(value) : bool         hint(prose "%1 is true as a condition of `expr`")
builtin $bool01(value) : value        hint(prose "1 when %1 is true, else 0")
builtin $binop(nat, value, value) : value hint(prose "operator %1 of `expr` on %2 and %3")
builtin $unop(nat, value) : value     hint(prose "operator %1 of `expr` on %2")
builtin $number_form(value) : value   hint(prose "the number of %1 when it is a numeric string, else %1")
builtin $mathfunc(nat, list) : value  hint(prose "function %1 of `expr` on %2")
builtin $join(list) : value           hint(prose "the string forms of %1, joined")
builtin $incr(value, value) : value   hint(prose "the sum of %1 and %2 by the rules of `incr`")
builtin $signed32(nat) : value        hint(prose "%1 as a signed 32-bit number")
builtin $list_append(value, list) : value hint(prose "the list %1 with the items %2 at its end")
builtin $items(value) : list          hint(prose "the items of the list %1")
builtin $list_of(value) : value       hint(prose "%1 as a list")
builtin $dict_pairs(value) : value    hint(prose "the keys and values of the dict %1")
builtin $lists_of_values(list) : value hint(prose "the list of the lists %1")
builtin $list_tail(value, nat) : value hint(prose "the items of %1 after the first %2")
builtin $llength(value) : nat         hint(prose "the count of items of %1")
builtin $lindex(value, value) : value hint(prose "the item %2 of %1")
builtin $lindex_path(list) : value    hint(prose "the item of the first of %1 at the other values as a path of indexes")
builtin $table_values(nat*) : list    hint(prose "the values of the slots and literals of the table %1")
builtin $lrange(value, value, value) : value hint(prose "the items of %1 from %2 to %3")
builtin $string_length(value) : nat   hint(prose "the count of characters of %1")
builtin $string_index(value, value) : value hint(prose "the character %2 of %1")
builtin $dict_get(value, value) : value hint(prose "the value of key %2 of the dict %1")
builtin $dict_exists(value, value) : value hint(prose "1 when the dict %1 has key %2, else 0")
builtin $dict_size(value) : value     hint(prose "the count of keys of the dict %1")
builtin $glob(value, value) : bool    hint(prose "%2 matches the glob pattern %1")
builtin $streq(value, value) : bool   hint(prose "%1 and %2 have the same string form")
builtin $int(value) : nat             hint(prose "the integer of %1")
builtin $pass_left(nat*, value, nat) : bool hint(prose "a list of %2 has items for pass %3 of the table %1")
builtin $epoch_changed() : bool       hint(prose "a core command changed since the code compiled")

;; ---- The rules of a whole Code ----

rule code/size
  hint(prose "The code has 1 to `max_ins` instructions.")
  -- |ins| > 0 and |ins| <= max_ins

rule code/counts
  hint(prose "The slots, the stack, and each table are inside their limits.")
  -- |names| <= max_slots and max_stack_of > 0 and max_stack_of <= max_stack
  -- |lits| <= max_items and |sites| <= max_items and |words| <= max_items
  -- |nodes| <= max_items and |tables| <= max_items
  -- all t in tables : |t| <= max_slots

rule code/opcodes
  hint(prose "Each instruction has an opcode of `Op`, also where no path goes.")
  -- all i in ins : $is_op(i.op)

rule code/named
  hint(prose "Named code has a hint for each name, and its one `ret` is the last instruction of the main code. The instructions that read a frame slot are in the rules of each instruction.")
  -- not named or |hints| == |names|
  -- not named or all k in 0 .. |ins| : ins[k].op != "ret" or k + 1 == $main_end()

builtin $main_end() : nat   hint(prose "the place after the last `ret`")

rule code/flow
  hint(algorithm "flow")
  hint(prose "A work list starts at 0 with depth 0 and no marks. For each instruction that a path reaches: its rule holds, the depth is at least its need, the depth after it is below the stack size, and each successor is an instruction. Two paths to one instruction give the same depth and the same marks.")

rule code/ranges
  hint(prose "Each range is inside the code. The targets of `break` and `continue` of a loop body are reached, at the depth of the loop, and each reached instruction of the body is at that depth or above, with the same marks below it.")
  -- all r in ranges : r.start <= r.end and r.end <= |ins|
  -- all r in ranges : all t in r.targets : t < |ins| and reach[t] and depth[t] == r.depth
  -- all r in ranges : all t in r.targets : all k in r.start .. r.end : not reach[k] or (depth[k] >= r.depth and $below(marks[k], r.depth) == $below(marks[t], r.depth))

rule code/units
  hint(algorithm "cycles")
  hint(prose "Each cycle of reached instructions goes through an instruction that uses a compute unit: `step`, `guard`, `guard_n`, `invoke`, `eval_cmd`, `foreach_next`, or `foreach_next_lists`. So the compute limit stops each loop.")
