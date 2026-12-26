# The command reference: array. The format is in
# docs/dev/reference-format.md.

command array {
    area dicts
    since 1.0.0-beta.1
    synopsis {array SUBCOMMAND ARRAYNAME ?ARG ...?}
    summary {The commands for arrays: set, read, list, test, and remove the elements of an array variable.}
    description {
        The commands for arrays. An array is a variable with elements, and each element has a name and a value: `name(element)`. An array has no value of its own, so the argument of each subcommand is the name of the array variable, and `array get` gives its elements as a list of names and values.

        The first argument names the subcommand, and a unique prefix of its name is enough: `array si a` is `array size a`. ARRAYNAME is the name of a variable of the current scope, as for `set`, so a name of a namespace such as `::cfg` works, and so does a name from `upvar`.

        An element name is any string, also an empty string or a string with spaces. A variable with no value and a variable with a plain value are both not arrays: `array exists` gives 0 for them, `array get`, `array names`, and `array size` give an empty result, and `array statistics` and `array startsearch` give an error.

        In ztcl, `array names` and `array get` give the elements in the order in which they were made. An element that is removed and set again goes to the end. Tcl gives them in the order of its hash table, so a script that needs an order calls `lsort`.
    }
    returns {The result of the subcommand.}
    see {set unset upvar dict {info exists}}
    release {Tcl 9.1 adds `array for` and `array default`.}
    difference {`array names` and `array get` give the elements in the order in which they were made. Tcl gives the order of its hash table.}
    difference {`array statistics` gives only the count of elements, such as `3 entries in table`. Tcl also describes the buckets of its hash table.}
    example {array set price {apple 3 pear 5}; array size price} 2
    example {set price(apple)} 3
    example {lsort [array names price]} {apple pear}
    example {array get price} {apple 3 pear 5} -note {The order in which the elements were made.}
    example {array si price} 2 -note {A unique prefix of a subcommand is the subcommand.}
    error {array bogus a} {unknown or ambiguous subcommand "bogus": must be anymore, default, donesearch, exists, for, get, names, nextelement, set, size, startsearch, statistics, or unset} {TCL LOOKUP SUBCOMMAND bogus} -tcl 9.1
    error {array bogus a} {unknown or ambiguous subcommand "bogus": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset} {TCL LOOKUP SUBCOMMAND bogus} -tcl 8.6

    subcommand set {
        synopsis {array set ARRAYNAME LIST}
        summary {Sets elements of an array from a list of names and values.}
        description {
            Sets an element for each name and value of LIST. An element that is there gets the new value, and the other elements of the array stay. When a name comes twice in LIST, the last value is the value.

            When ARRAYNAME has no variable, `array set` makes an array. An empty LIST makes an empty array, which `array exists` sees. A variable with a plain value is an error.
        }
        returns {An empty string.}
        see {{array get} set dict}
        argument ARRAYNAME {
            type {variable name}
            summary {The array to set.}
        }
        argument LIST {
            type list
            summary {A list with an even count of elements: each name followed by its value.}
        }
        example {array set a {x 1 y 2}; array get a} {x 1 y 2}
        example {array set a {y 9 z 3}; array get a} {x 1 y 9 z 3}
        example {array set b {k 1 k 2}; array get b} {k 2}
        example {array set e {}; array exists e} 1
        error {array set c {x 1 y}} {list must have an even number of elements} {TCL ARGUMENT FORMAT}
        error {set s 1; array set s {a 1}} {can't set "s(a)": variable isn't array} {TCL LOOKUP VARNAME s} -note {The message names the first element.}
        error {array set s {}} {can't array set "s": variable isn't array} {TCL WRITE ARRAY}
        error {array set} {wrong # args: should be "array set arrayName list"} {TCL WRONGARGS}
    }

    subcommand get {
        synopsis {array get ARRAYNAME ?PATTERN?}
        summary {Gives the names and the values of the elements of an array as a list.}
        description {
            Gives a list with the name and the value of each element, in the order in which the elements were made. With PATTERN, the list has only the elements whose names match the glob pattern, with the rules of `string match`.

            A variable that is not an array, and a name with no variable, give an empty list. The list is a valid `dict` value and a valid LIST of `array set`.
        }
        returns {A list of names and values, empty when no element matches.}
        see {{array set} {array names} {dict get}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array to read.}
        }
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names of the elements to give.}
        }
        example {array set g {x 1 y 2 xy 3}; array get g} {x 1 y 2 xy 3}
        example {array get g x*} {x 1 xy 3}
        example {array get g {[y]}} {y 2}
        example {array get nope} {}
        example {dict get [array get g] y} 2
        error {array get} {wrong # args: should be "array get arrayName ?pattern?"} {TCL WRONGARGS}
        error {array get g x y} {wrong # args: should be "array get arrayName ?pattern?"} {TCL WRONGARGS}
    }

    subcommand names {
        synopsis {array names ARRAYNAME ?MODE? ?PATTERN?}
        summary {Gives the names of the elements of an array.}
        description {
            Gives the name of each element, in the order in which the elements were made. With PATTERN, it gives only the names that match. MODE says how PATTERN matches: `-glob` (the default) with the rules of `string match`, `-exact` for the same text, and `-regexp` for a regular expression with the rules of `regexp`.

            With one argument after ARRAYNAME, that argument is PATTERN, also when it starts with `-`: `array names a -exact` gives the elements with the name `-exact`. A variable that is not an array gives an empty list.
        }
        returns {A list of element names.}
        see {{array get} {array size} lsort}
        argument ARRAYNAME {
            type {variable name}
            summary {The array to read.}
        }
        argument MODE {
            type option
            optional
            default -glob
            summary {How PATTERN matches a name.}
            choice -glob {A glob pattern of `string match`.}
            choice -exact {The same text.}
            choice -regexp {A regular expression of `regexp`.}
        }
        argument PATTERN {
            type pattern
            optional
            summary {The names to give, read by MODE.}
        }
        example {array set n {b 1 a 2 ab 3}; array names n} {b a ab}
        example {array names n a*} {a ab}
        example {array names n -exact a} a
        example {array names n -regexp {^.$}} {b a}
        example {array names n -exact} {} -note {One argument is a PATTERN.}
        example {lsort [array names n]} {a ab b}
        error {array names n -bogus x} {bad option "-bogus": must be -exact, -glob, or -regexp} {TCL LOOKUP INDEX option -bogus}
        error {array names n -regexp (} {cannot compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 9.1
        error {array names n -regexp (} {couldn't compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 8.6
        error {array names n -glob x y} {wrong # args: should be "array names arrayName ?mode? ?pattern?"} {TCL WRONGARGS}
    }

    subcommand exists {
        synopsis {array exists ARRAYNAME}
        summary {Tests if a variable is an array.}
        description {
            Gives 1 when ARRAYNAME is an array variable, also an empty array, and 0 for a variable with a plain value or a name with no variable.
        }
        returns {1 or 0.}
        see {{info exists} {array size}}
        argument ARRAYNAME {
            type {variable name}
            summary {The variable to test.}
        }
        example {array set x {a 1}; array exists x} 1
        example {array set empty {}; array exists empty} 1
        example {set plain 5; array exists plain} 0
        example {array exists nope} 0
        error {array exists} {wrong # args: should be "array exists arrayName"} {TCL WRONGARGS}
    }

    subcommand size {
        synopsis {array size ARRAYNAME}
        summary {Gives the count of elements of an array.}
        description {
            Gives the count of elements. An empty array, a variable with a plain value, and a name with no variable give 0.
        }
        returns {A non-negative integer.}
        see {{array names} {dict size} llength}
        argument ARRAYNAME {
            type {variable name}
            summary {The array to count.}
        }
        example {array set s {a 1 b 2 c 3}; array size s} 3
        example {array size nope} 0
        example {set plain 1; array size plain} 0
        error {array size} {wrong # args: should be "array size arrayName"} {TCL WRONGARGS}
        error {array size s extra} {wrong # args: should be "array size arrayName"} {TCL WRONGARGS}
    }

    subcommand unset {
        synopsis {array unset ARRAYNAME ?PATTERN?}
        summary {Removes the elements of an array that match a pattern, or the whole array.}
        description {
            With PATTERN, removes each element whose name matches the glob pattern, with the rules of `string match`, and the array stays, also when it has no element left. The unset traces of each such element run. With no PATTERN, removes the whole array variable, as `unset` does.

            A name with no variable is no error. A variable with a plain value stays as it is.
        }
        returns {An empty string.}
        see {unset {array set}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array.}
        }
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names of the elements to remove.}
        }
        example {array set u {x1 1 x2 2 y 3}; array unset u x*; array names u} y
        example {array unset u; info exists u} 0
        example {array unset nope} {}
        example {set plain 5; array unset plain; set plain} 5
        error {array unset} {wrong # args: should be "array unset arrayName ?pattern?"} {TCL WRONGARGS}
    }

    subcommand for {
        synopsis {array for {KEYVAR VALUEVAR} ARRAYNAME BODY}
        summary {Runs a script for each element of an array, with its name and value in two variables.}
        description {
            Sets KEYVAR to the name and VALUEVAR to the value of each element, in the order in which the elements were made, and runs BODY each time. `break` ends the loop and `continue` goes to the next element. The first argument is a list of exactly two variable names.

            The loop goes through the names that the array has at the start. A value that BODY changes does not change the value of VALUEVAR of that turn.

            The subcommand is in Tcl 9.1 only.
        }
        returns {An empty string.}
        tcl 9.1
        see {foreach {dict for} {array get}}
        argument KEYVAR {
            type {variable name}
            summary {The variable of the name of the element: the first element of the list.}
        }
        argument VALUEVAR {
            type {variable name}
            summary {The variable of the value of the element: the second element of the list.}
        }
        argument ARRAYNAME {
            type {variable name}
            summary {The array.}
        }
        argument BODY {
            type script
            summary {The script to run for each element.}
        }
        example {array set f {a 1 b 2}; array for {k v} f {lappend out $k=$v}; set out} {a=1 b=2}
        example {array for {k v} f {if {$k eq "a"} break}; set k} a
        example {array for {k v} f {set f($k) 9; lappend seen $v}; set seen} {1 2}
        error {array for {k v} nope {}} {"nope" isn't an array} {TCL LOOKUP ARRAY nope}
        error {array for k f {}} {must have two variable names} NONE
        error {array for {k v} f} {wrong # args: should be "array for {key value} arrayName body"} {TCL WRONGARGS} -tcl 8.6
        error {array for {k v} f} {wrong # args: should be "array for {key value} arrayName script"} {TCL WRONGARGS} -tcl 9.1
    }

    subcommand default {
        synopsis {array default set ARRAYNAME VALUE}
        synopsis {array default get ARRAYNAME}
        synopsis {array default exists ARRAYNAME}
        synopsis {array default unset ARRAYNAME}
        summary {Sets, reads, tests, or removes the value that a read of a missing element of an array gives.}
        description {
            An array can have a default value. A read of an element that the array does not have gives the default value in place of an error, so `incr` and `append` on a missing element start from it.

            - `set` gives the array the default VALUE. It makes an empty array when ARRAYNAME has no variable.
            - `get` gives the default value. An array with no default is an error.
            - `exists` gives 1 when the array has a default, and 0 when it has none or when ARRAYNAME has no variable.
            - `unset` removes the default. An array with no default is no error.

            The default makes no element: `info exists`, `array names`, `array get`, and `array size` do not see it.

            The subcommand is in Tcl 9.1 only.
        }
        returns {The default value for `get`, 1 or 0 for `exists`, and an empty string for `set` and `unset`.}
        tcl 9.1
        see {{array set} {dict getwithdefault} {info exists}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array.}
        }
        argument VALUE {
            type string
            summary {The default value of `set`.}
        }
        example {array default set cnt 0; incr cnt(apple); set cnt(apple)} 1
        example {set cnt(pear)} 0
        example {array default get cnt} 0
        example {array size cnt} 1 -note {The default makes no element.}
        example {array default exists cnt} 1
        example {array default unset cnt; array default exists cnt} 0
        example {array default exists nope} 0
        error {array set h {}; array default get h} {array has no default value} NONE
        error {array default get nope} {"nope" isn't an array} {TCL LOOKUP ARRAY nope}
        error {array default bogus cnt} {bad option "bogus": must be get, set, exists, or unset} {TCL LOOKUP INDEX option}
        error {set plain 1; array default set plain 0} {can't array default set "plain": variable isn't array} NONE
        error {array default set cnt} {wrong # args: should be "::tcl::array::default set arrayName value"} {TCL WRONGARGS}
        error {array default get} {wrong # args: should be "array default option arrayName ?value?"} {TCL WRONGARGS}
    }

    subcommand statistics {
        synopsis {array statistics ARRAYNAME}
        summary {Gives a line of text with the count of elements of an array.}
        description {
            Gives the text `N entries in table`, with N the count of elements. A script reads the count with `array size`.
        }
        returns {A line of text.}
        see {{array size}}
        difference {Tcl also gives the counts of the buckets of its hash table.}
        argument ARRAYNAME {
            type {variable name}
            summary {The array.}
        }
        example {array set st {a 1 b 2 c 3}; array statistics st} {3 entries in table}
        example {array set none {}; array statistics none} {0 entries in table}
        error {array statistics nope} {"nope" isn't an array} {TCL LOOKUP ARRAY nope}
        error {array statistics} {wrong # args: should be "array statistics arrayName"} {TCL WRONGARGS}
    }

    subcommand startsearch {
        synopsis {array startsearch ARRAYNAME}
        summary {Starts a search through the elements of an array, and gives its id.}
        description {
            Starts a search: the old way to go through an array one element at a time, with `array nextelement`, `array anymore`, and `array donesearch`. The id has the form `s-N-ARRAYNAME`, with N the count of searches of the array. An array can have more than one search at a time.

            A new element of the array ends each search of it: a later use of the id is an error. Use `array for` in Tcl 9.1, or `foreach` over `array names`, in place of a search.
        }
        returns {The id of the search, such as `s-1-a`.}
        see {{array nextelement} {array anymore} {array donesearch} {array for}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array to go through.}
        }
        example {array set c {p 1 q 2}; set id [array startsearch c]} s-1-c
        example {array startsearch c} s-2-c
        example {set id2 [array startsearch c]; set c(new) 3; catch {array nextelement c $id2}} 1 -note {A new element ends the search.}
        error {array startsearch nope} {"nope" isn't an array} {TCL LOOKUP ARRAY nope}
        error {array startsearch} {wrong # args: should be "array startsearch arrayName"} {TCL WRONGARGS}
    }

    subcommand nextelement {
        synopsis {array nextelement ARRAYNAME SEARCHID}
        summary {Gives the name of the next element of a search.}
        description {
            Gives the name of the next element of the search SEARCHID of `array startsearch`, in the order in which the elements were made. After the last element it gives an empty string, so a script tests `array anymore` first when an element can have an empty name.
        }
        returns {An element name, or an empty string at the end.}
        see {{array startsearch} {array anymore}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array of the search.}
        }
        argument SEARCHID {
            type {search id}
            summary {The id of `array startsearch`.}
        }
        example {array set c {p 1 q 2}; set id [array startsearch c]; array nextelement c $id} p
        example {array nextelement c $id} q
        example {array nextelement c $id} {}
        error {array nextelement c bad} {illegal search identifier "bad"} {TCL LOOKUP ARRAYSEARCH bad}
        error {array nextelement c s-9-c} {couldn't find search "s-9-c"} {TCL LOOKUP ARRAYSEARCH s-9-c}
        error {array nextelement c} {wrong # args: should be "array nextelement arrayName searchId"} {TCL WRONGARGS}
    }

    subcommand anymore {
        synopsis {array anymore ARRAYNAME SEARCHID}
        summary {Tests if a search has more elements.}
        description {
            Gives 1 when `array nextelement` of the search SEARCHID has one more element to give, and 0 at the end.
        }
        returns {1 or 0.}
        see {{array nextelement} {array startsearch}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array of the search.}
        }
        argument SEARCHID {
            type {search id}
            summary {The id of `array startsearch`.}
        }
        example {array set c {p 1}; set id [array startsearch c]; array anymore c $id} 1
        example {array nextelement c $id; array anymore c $id} 0
        error {array anymore c bad} {illegal search identifier "bad"} {TCL LOOKUP ARRAYSEARCH bad}
        error {array anymore c} {wrong # args: should be "array anymore arrayName searchId"} {TCL WRONGARGS}
    }

    subcommand donesearch {
        synopsis {array donesearch ARRAYNAME SEARCHID}
        summary {Ends a search and frees its id.}
        description {
            Ends the search SEARCHID. A later use of the id is an error.
        }
        returns {An empty string.}
        see {{array startsearch}}
        argument ARRAYNAME {
            type {variable name}
            summary {The array of the search.}
        }
        argument SEARCHID {
            type {search id}
            summary {The id of `array startsearch`.}
        }
        example {array set c {p 1}; set id [array startsearch c]; array donesearch c $id} {}
        example {catch {array anymore c $id}} 1 -note {The id is gone.}
        error {array set d {p 1}; set i [array startsearch d]; array donesearch d $i; array donesearch d $i} {couldn't find search "s-1-d"} {TCL LOOKUP ARRAYSEARCH s-1-d}
        error {array donesearch d bogus} {illegal search identifier "bogus"} {TCL LOOKUP ARRAYSEARCH bogus}
        error {array donesearch d} {wrong # args: should be "array donesearch arrayName searchId"} {TCL WRONGARGS}
    }
}
