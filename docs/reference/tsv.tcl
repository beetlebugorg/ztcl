# The command reference: tsv. The format is in
# docs/dev/reference-format.md.

command tsv {
    area threads
    since 1.0.0-beta.1
    capability thread
    flags {--allow thread}
    synopsis {tsv::COMMAND ARRAY ?ARG ...?}
    summary {The shared variables of the threads: arrays that each thread of a group can read and change.}
    description {
        The commands of `tsv` keep arrays of the thread group. Each thread of the group sees the same arrays, and each command runs under the lock of its array, so one command is one step that no other thread splits. Two threads that use two arrays do not wait for each other.

        Each command is a command of its own in the namespace `tsv`, such as `tsv::set`. There is no ensemble `tsv`: this reference gives each command a page under `tsv`. The commands exist only with the capability `thread`. The `ztcl` program flag is `--allow thread`.

        A value crosses into an array as a copy that keeps its kind: a list stays a list and a number stays a number, so the list commands change a list in place with no parse. `tsv::lappend`, `tsv::lpush` at the end, and `tsv::lpop` at the end take amortized constant time. An array comes into being at the first command that sets an element of it, and goes with `tsv::unset`.

        An element that does not exist gives `no key ARRAY(ELEMENT)`, and an array that does not exist gives `"ARRAY" is not a thread shared array`, each with `-errorcode NONE`. A wrong count of arguments gives the usage of the command, and for some commands that usage has the words of the call in place of `array key`.
    }
    returns {The result of the command.}
    names {tsv::append tsv::array tsv::exists tsv::get tsv::handlers tsv::incr tsv::keyldel tsv::keylget tsv::keylkeys tsv::keylset tsv::lappend tsv::lindex tsv::linsert tsv::llength tsv::lock tsv::lpop tsv::lpush tsv::lrange tsv::lreplace tsv::lsearch tsv::lset tsv::move tsv::names tsv::object tsv::pop tsv::set tsv::unset}
    see {thread tpool array}
    difference {A value keeps its list and number forms, and no value is shared by pointer.}
    difference {`tsv::array bind`, `tsv::array unbind`, and the persistent storage handlers are absent. `tsv::array isbound` gives 0.}
    example {
        tsv::set cfg mode fast
        set t [thread::create]
        thread::send $t {tsv::get cfg mode}
    } fast -note {A thread reads the value that the main thread set.}
    example {
        set t [thread::create]
        thread::send $t {tsv::incr stats hits 5}
        tsv::get stats hits
    } 5
    error {tsv::get nope x} {"nope" is not a thread shared array} NONE
    error {
        tsv::set a x 1
        tsv::get a nope
    } {no key a(nope)} NONE

    subcommand set {
        synopsis {tsv::set ARRAY ELEMENT ?VALUE?}
        summary {Sets or gives the value of an element of a shared array.}
        description {The command `tsv::set` sets the element ELEMENT of the shared array ARRAY to VALUE and gives VALUE. It makes the array and the element when they do not exist. With no VALUE, it gives the value of the element, as `tsv::get` does.}
        returns {The value of the element.}
        see {{tsv get} {tsv exists} set}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument VALUE {
            type string
            optional
            summary {The new value.}
        }
        example {tsv::set cfg mode fast} fast
        example {
            tsv::set cfg mode fast
            tsv::set cfg mode
        } fast
        error {tsv::set a} {wrong # args: should be "tsv::set array key ?args?"} {TCL WRONGARGS}
        error {tsv::set nope x} {"nope" is not a thread shared array} NONE
        error {
            tsv::set a x 1
            tsv::set a nope
        } {no key a(nope)} NONE
    }

    subcommand get {
        synopsis {tsv::get ARRAY ELEMENT ?VARNAME?}
        summary {Gives the value of an element of a shared array.}
        description {The command `tsv::get` gives the value of the element ELEMENT of ARRAY. With VARNAME, it gives 1 and puts the value in the variable when the element exists, and gives 0 and leaves the variable as it is when it does not, so the form is a test and a read in one step.}
        returns {The value, or 1 or 0 with VARNAME.}
        see {{tsv set} {tsv exists}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument VARNAME {
            type {variable name}
            optional
            summary {The variable for the value.}
        }
        example {
            tsv::set a x 1
            tsv::get a x
        } 1
        example {
            tsv::set a x 1
            list [tsv::get a x v] $v
        } {1 1}
        example {
            tsv::set a x 1
            tsv::get a nope v
        } 0
        error {tsv::get} {wrong # args: should be "tsv::get array key ?args?"} {TCL WRONGARGS}
        error {
            tsv::set a x 1
            tsv::get a nope
        } {no key a(nope)} NONE
        error {tsv::get nope x} {"nope" is not a thread shared array} NONE
    }

    subcommand exists {
        synopsis {tsv::exists ARRAY ELEMENT}
        summary {Tests if an element of a shared array exists.}
        description {The command `tsv::exists` gives 1 when the array ARRAY has the element ELEMENT, and 0 when it does not or when the array does not exist. It needs ELEMENT: for an array, test `tsv::array size` or `tsv::names`.}
        returns {1 or 0.}
        see {{tsv get} {tsv names}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        example {
            tsv::set a x 1
            tsv::exists a x
        } 1
        example {tsv::exists nope x} 0
        error {tsv::exists a} {wrong # args: should be "tsv::exists array key ?args?"} {TCL WRONGARGS}
    }

    subcommand unset {
        synopsis {tsv::unset ARRAY ?ELEMENT ...?}
        summary {Removes elements of a shared array, or the whole array.}
        description {The command `tsv::unset` removes each ELEMENT of ARRAY. With no ELEMENT, it removes the array. An element or an array that does not exist is an error.}
        returns {An empty string.}
        see {{tsv pop} {tsv array} unset}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            optional
            repeats
            summary {An element to remove.}
        }
        example {
            tsv::set b k 1
            tsv::set b j 2
            tsv::unset b k
            tsv::array names b
        } j
        example {
            tsv::set b k 1
            tsv::unset b
            tsv::names b
        } {}
        error {tsv::unset} {wrong # args: should be "tsv::unset array ?key ...?"} {TCL WRONGARGS}
        error {tsv::unset nope} {"nope" is not a thread shared array} NONE
        error {
            tsv::set a x 1
            tsv::unset a nope
        } {no key a(nope)} NONE
    }

    subcommand incr {
        synopsis {tsv::incr ARRAY ELEMENT ?N?}
        summary {Adds an integer to an element of a shared array.}
        description {The command `tsv::incr` adds N, 1 by default, to the integer in the element and gives the new value. An element that does not exist starts at 0. The read and the write are one step under the lock of the array, so two threads that count in one element lose no count.}
        returns {The new integer.}
        see {{tsv set} incr}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument N {
            type integer
            optional
            default 1
            summary {The amount to add.}
        }
        example {tsv::incr c n} 1
        example {
            tsv::incr c2 n 5
            tsv::incr c2 n -2
        } 3
        error {tsv::incr} {wrong # args: should be "tsv::incr array key ?args?"} {TCL WRONGARGS}
        error {
            tsv::set c s abc
            tsv::incr c s
        } {expected integer but got "abc"} {TCL VALUE NUMBER}
        error {tsv::incr c n x} {expected integer but got "x"} {TCL VALUE NUMBER}
    }

    subcommand append {
        synopsis {tsv::append ARRAY ELEMENT VALUE ?VALUE ...?}
        summary {Adds text to the end of an element of a shared array.}
        description {The command `tsv::append` adds each VALUE to the end of the text of the element and gives the new text. An element that does not exist starts empty.}
        returns {The new text.}
        see {{tsv lappend} append}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument VALUE {
            type string
            repeats
            summary {Text to add.}
        }
        example {tsv::append c t ab} ab
        example {
            tsv::append c2 t ab
            tsv::append c2 t cd ef
        } abcdef
        error {tsv::append} {wrong # args: should be "tsv::append array key ?args?"} {TCL WRONGARGS}
        error {tsv::append c t} {wrong # args: should be "tsv::append c t value ?value ...?"} {TCL WRONGARGS}
    }

    subcommand lappend {
        synopsis {tsv::lappend ARRAY ELEMENT VALUE ?VALUE ...?}
        summary {Adds elements to the end of a list in a shared array.}
        description {The command `tsv::lappend` adds each VALUE as an element to the end of the list in the element, and gives the new list. An element that does not exist starts as an empty list. The list grows in place, so each call is amortized constant time.}
        returns {The new list.}
        see {{tsv lpush} {tsv lpop} lappend}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument VALUE {
            type string
            repeats
            summary {An element to add.}
        }
        example {tsv::lappend l x a} a
        example {
            tsv::lappend l2 x a
            tsv::lappend l2 x b {c d}
        } {a b {c d}}
        error {tsv::lappend} {wrong # args: should be "tsv::lappend array key ?args?"} {TCL WRONGARGS}
        error {tsv::lappend l x} {wrong # args: should be "tsv::lappend l x value ?value ...?"} {TCL WRONGARGS}
    }

    subcommand lindex {
        synopsis {tsv::lindex ARRAY ELEMENT INDEX}
        summary {Gives one element of a list in a shared array.}
        description {The command `tsv::lindex` gives the element at INDEX of the list in the element, as `lindex` does with one index. An index before the start or after the end gives an empty string.}
        returns {The element, or an empty string.}
        see {{tsv lrange} {tsv llength} lindex}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument INDEX {
            type index
            summary {An integer, `end`, or `end-N`.}
        }
        example {
            tsv::set l x {a b c}
            tsv::lindex l x 1
        } b
        example {
            tsv::set l x {a b c}
            tsv::lindex l x end
        } c
        example {
            tsv::set l x {a b c}
            tsv::lindex l x 9
        } {}
        error {
            tsv::set l x {a b c}
            tsv::lindex l x bad
        } {bad index "bad": must be integer?[+-]integer? or end?[+-]integer?} {TCL VALUE INDEX}
        error {
            tsv::set l x {a b c}
            tsv::lindex l x
        } {wrong # args: should be "tsv::lindex l x index"} {TCL WRONGARGS}
        error {
            tsv::set l x {a b c}
            tsv::lindex l nope 0
        } {no key l(nope)} NONE
    }

    subcommand llength {
        synopsis {tsv::llength ARRAY ELEMENT}
        summary {Gives the count of elements of a list in a shared array.}
        description {The command `tsv::llength` gives the count of elements of the list in the element.}
        returns {A non-negative integer.}
        see {{tsv lindex} llength}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        example {
            tsv::set l x {a b c}
            tsv::llength l x
        } 3
        example {
            tsv::set l e {}
            tsv::llength l e
        } 0
        error {tsv::llength l} {wrong # args: should be "tsv::llength array key ?args?"} {TCL WRONGARGS}
        error {
            tsv::set l x {a b c}
            tsv::llength l nope
        } {no key l(nope)} NONE
    }

    subcommand lrange {
        synopsis {tsv::lrange ARRAY ELEMENT FIRST LAST}
        summary {Gives a range of the elements of a list in a shared array.}
        description {The command `tsv::lrange` gives the elements from FIRST to LAST of the list in the element, as `lrange` does. A range with no element gives an empty list.}
        returns {A list.}
        see {{tsv lindex} lrange}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument FIRST {
            type index
            summary {The index of the first element.}
        }
        argument LAST {
            type index
            summary {The index of the last element.}
        }
        example {
            tsv::set l x {a b c}
            tsv::lrange l x 1 end
        } {b c}
        example {
            tsv::set l x {a b c}
            tsv::lrange l x 5 9
        } {}
        error {
            tsv::set l x {a b c}
            tsv::lrange l x 0
        } {wrong # args: should be "tsv::lrange l x first last"} {TCL WRONGARGS}
    }

    subcommand linsert {
        synopsis {tsv::linsert ARRAY ELEMENT INDEX VALUE ?VALUE ...?}
        summary {Puts elements into a list in a shared array.}
        description {The command `tsv::linsert` puts each VALUE into the list in the element before the element at INDEX, as `linsert` does, and changes the list in place. `end` puts them after the last element.}
        returns {An empty string.}
        see {{tsv lpush} {tsv lreplace} linsert}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument INDEX {
            type index
            summary {The place of the new elements.}
        }
        argument VALUE {
            type string
            repeats
            summary {An element to put in.}
        }
        example {
            tsv::set l x {a b}
            tsv::linsert l x 1 Q
            tsv::get l x
        } {a Q b}
        example {
            tsv::set l x {a b}
            tsv::linsert l x end R S
            tsv::get l x
        } {a b R S}
        error {
            tsv::set l x {a b}
            tsv::linsert l x 1
        } {wrong # args: should be "tsv::linsert l x index element ?element ...?"} {TCL WRONGARGS}
    }

    subcommand lreplace {
        synopsis {tsv::lreplace ARRAY ELEMENT FIRST LAST ?VALUE ...?}
        summary {Replaces a range of a list in a shared array.}
        description {The command `tsv::lreplace` replaces the elements from FIRST to LAST of the list in the element with the VALUE words, as `lreplace` does, and changes the list in place. With no VALUE, it removes the range.}
        returns {An empty string.}
        see {{tsv linsert} {tsv lset} lreplace}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument FIRST {
            type index
            summary {The index of the first element to replace.}
        }
        argument LAST {
            type index
            summary {The index of the last element to replace.}
        }
        argument VALUE {
            type string
            optional
            repeats
            summary {A new element.}
        }
        example {
            tsv::set l x {a b c}
            tsv::lreplace l x 0 1 Z
            tsv::get l x
        } {Z c}
        example {
            tsv::set l x {a b c}
            tsv::lreplace l x 0 0
            tsv::get l x
        } {b c}
        error {
            tsv::set l x {a b c}
            tsv::lreplace l x 0
        } {wrong # args: should be "tsv::lreplace l x first last ?element ...?"} {TCL WRONGARGS}
    }

    subcommand lsearch {
        synopsis {tsv::lsearch ARRAY ELEMENT ?MODE? PATTERN}
        summary {Finds an element of a list in a shared array.}
        description {The command `tsv::lsearch` searches the list in the element for PATTERN with `lsearch`, and gives the index of the first match or -1. MODE is one option of `lsearch`, such as `-exact`, `-glob` (the default), `-regexp`, `-nocase`, `-all`, or `-inline`.}
        returns {The result of `lsearch`: an index or -1, or a list with `-all` or `-inline`.}
        see {{tsv lindex} lsearch}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument MODE {
            type {an option of lsearch}
            optional
            default -glob
            summary {How to match.}
        }
        argument PATTERN {
            type {glob pattern, value, or regular expression}
            summary {What to find.}
        }
        example {
            tsv::set l x {apple box ant}
            tsv::lsearch l x b*
        } 1
        example {
            tsv::set l x {apple box ant}
            tsv::lsearch l x -exact a*
        } -1
        example {
            tsv::set l x {a b a}
            tsv::lsearch l x -all a
        } {0 2}
        error {
            tsv::set l x {a b}
            tsv::lsearch l x
        } {wrong # args: should be "tsv::lsearch l x ?mode? pattern"} {TCL WRONGARGS}
        error {
            tsv::set l x {a b}
            tsv::lsearch l x -bogus a
        } {bad option "-bogus": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, -stride, or -subindices} {TCL LOOKUP INDEX option -bogus} -tcl 9.1
        error {
            tsv::set l x {a b}
            tsv::lsearch l x -bogus a
        } {bad option "-bogus": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices} {TCL LOOKUP INDEX option -bogus} -tcl 8.6
        release {The message of a bad MODE lists the options of `lsearch` of the release, and Tcl 9.1 has `-stride`.}
    }

    subcommand lset {
        synopsis {tsv::lset ARRAY ELEMENT INDEX ?INDEX ...? VALUE}
        summary {Sets one element of a list in a shared array.}
        description {The command `tsv::lset` sets the element at INDEX of the list in the element to VALUE, as `lset` does, and gives the new list. Two or more INDEX words are a path into nested lists. An index past the end is an error.}
        returns {The new list.}
        see {{tsv lreplace} lset}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument INDEX {
            type index
            repeats
            summary {An index, or one step of a path.}
        }
        argument VALUE {
            type string
            summary {The new element.}
        }
        example {
            tsv::set l x {a b c}
            tsv::lset l x 0 Y
        } {Y b c}
        example {
            tsv::set n x {{a b} {c d}}
            tsv::lset n x 1 0 Q
        } {{a b} {Q d}}
        error {
            tsv::set l x {a b c}
            tsv::lset l x 9 Y
        } {index "9" out of range} {TCL VALUE INDEX OUTOFRANGE} -tcl 9.1
        error {
            tsv::set l x {a b c}
            tsv::lset l x 9 Y
        } {list index out of range} {TCL OPERATION LSET BADINDEX} -tcl 8.6
        error {tsv::lset nothere x 0 a} {"nothere" is not a thread shared array} NONE
        release {The message of an index past the end is the message of `lset` of the release.}
    }

    subcommand lpush {
        synopsis {tsv::lpush ARRAY ELEMENT VALUE ?INDEX?}
        summary {Puts one element into a list in a shared array, at the start by default.}
        description {The command `tsv::lpush` puts VALUE into the list in the element before the element at INDEX, 0 by default, so with no INDEX it goes at the start. `end` puts it at the end in amortized constant time. An element that does not exist starts as an empty list.}
        returns {An empty string.}
        see {{tsv lpop} {tsv lappend} {tsv linsert}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument VALUE {
            type string
            summary {The element to put in.}
        }
        argument INDEX {
            type index
            optional
            default 0
            summary {The place of the new element.}
        }
        example {
            tsv::set l x {b c}
            tsv::lpush l x a
            tsv::get l x
        } {a b c}
        example {
            tsv::set l x {b c}
            tsv::lpush l x d end
            tsv::get l x
        } {b c d}
        error {
            tsv::set l x {b c}
            tsv::lpush l x
        } {wrong # args: should be "tsv::lpush l x element ?index?"} {TCL WRONGARGS}
    }

    subcommand lpop {
        synopsis {tsv::lpop ARRAY ELEMENT ?INDEX?}
        summary {Removes one element of a list in a shared array and gives it.}
        description {The command `tsv::lpop` removes the element at INDEX, 0 by default, of the list in the element, and gives it. With `end` it removes the last element in amortized constant time, so `tsv::lappend` and `tsv::lpop ... end` are a stack, and `tsv::lappend` and `tsv::lpop` are a queue. An empty list, or an index past the end, gives an empty string and leaves the list as it is.}
        returns {The removed element, or an empty string.}
        see {{tsv lpush} {tsv lappend} {tsv pop}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument INDEX {
            type index
            optional
            default 0
            summary {The index of the element to remove.}
        }
        example {
            tsv::set l x {a b c}
            list [tsv::lpop l x] [tsv::get l x]
        } {a {b c}}
        example {
            tsv::set l x {a b c}
            tsv::lpop l x end
        } c
        example {
            tsv::set l x {}
            tsv::lpop l x
        } {}
        error {tsv::lpop l} {wrong # args: should be "tsv::lpop array key ?args?"} {TCL WRONGARGS}
    }

    subcommand pop {
        synopsis {tsv::pop ARRAY ELEMENT}
        summary {Gives the value of an element of a shared array and removes the element.}
        description {The command `tsv::pop` gives the value of the element and removes the element, in one step under the lock of the array.}
        returns {The value of the element.}
        see {{tsv get} {tsv unset} {tsv lpop}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        example {
            tsv::set q job 42
            list [tsv::pop q job] [tsv::exists q job]
        } {42 0}
        error {tsv::pop} {wrong # args: should be "tsv::pop array key ?args?"} {TCL WRONGARGS}
        error {
            tsv::set q job 42
            tsv::pop q nope
        } {no key q(nope)} NONE
    }

    subcommand move {
        synopsis {tsv::move ARRAY ELEMENT NEWNAME}
        summary {Gives an element of a shared array a new name.}
        description {The command `tsv::move` moves the value of ELEMENT to the element NEWNAME of the same array, and removes ELEMENT. NEWNAME must not exist.}
        returns {An empty string.}
        see {{tsv set} {tsv unset}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The element to move.}
        }
        argument NEWNAME {
            type string
            summary {The new name of the element.}
        }
        example {
            tsv::set m a 1
            tsv::move m a b
            list [tsv::get m b] [tsv::exists m a]
        } {1 0}
        error {tsv::move m} {wrong # args: should be "tsv::move array key ?args?"} {TCL WRONGARGS}
        error {
            tsv::set m a 1
            tsv::move m nope c
        } {no key m(nope)} NONE
        error {
            tsv::set m a 1
            tsv::set m c 3
            tsv::move m a c
        } {key "c" exists} NONE
    }

    subcommand names {
        synopsis {tsv::names ?PATTERN?}
        summary {Gives the names of the shared arrays.}
        description {The command `tsv::names` gives the name of each shared array of the group, or of each one whose name matches the glob PATTERN, in no set order.}
        returns {A list of array names.}
        see {{tsv array} {array names}}
        argument PATTERN {
            type {glob pattern}
            optional
            default *
            summary {The names to give.}
        }
        example {
            tsv::set a x 1
            tsv::set b x 1
            lsort [tsv::names]
        } {a b}
        example {
            tsv::set apple x 1
            tsv::set box x 1
            lsort [tsv::names a*]
        } {a apple} -note {The arrays a and apple match.}
        error {tsv::names a b} {wrong # args: should be "tsv::names ?pattern?"} {TCL WRONGARGS}
    }

    subcommand array {
        synopsis {tsv::array set ARRAY LIST}
        synopsis {tsv::array reset ARRAY LIST}
        synopsis {tsv::array get ARRAY ?PATTERN?}
        synopsis {tsv::array names ARRAY ?PATTERN?}
        synopsis {tsv::array size ARRAY}
        synopsis {tsv::array isbound ARRAY}
        summary {Works on a whole shared array: set, reset, get, names, and size.}
        description {
            The command `tsv::array` works on all the elements of ARRAY:

            - `set` sets the elements of LIST, a list of names and values, and keeps the other elements.
            - `reset` removes each element and then sets the elements of LIST.
            - `get` gives a list of names and values, of each element or of each element whose name matches the glob PATTERN.
            - `names` gives the names of the elements, or of those that match PATTERN.
            - `size` gives the count of elements.
            - `isbound` gives 0: ztcl has no storage handlers.

            An array that does not exist has no elements, so `get`, `names`, and `size` give an empty list or 0.
        }
        returns {An empty string for `set` and `reset`, else a list or a count.}
        see {{tsv names} array}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument LIST {
            type {list of names and values}
            summary {The elements to set, with an even count of words.}
        }
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names of the elements to give.}
        }
        example {
            tsv::array set z {k1 v1 k2 v2}
            lsort [tsv::array names z]
        } {k1 k2}
        example {
            tsv::array set z {k1 v1 k2 v2}
            tsv::array get z k1
        } {k1 v1}
        example {
            tsv::array set z {k1 v1 k2 v2}
            tsv::array reset z {k3 v3}
            tsv::array get z
        } {k3 v3}
        example {
            tsv::array set y {k1 v1 k2 v2}
            tsv::array size y
        } 2
        example {tsv::array size nope} 0
        error {tsv::array} {wrong # args: should be "tsv::array option array"} {TCL WRONGARGS}
        error {tsv::array bogus z} {bad option "bogus": must be set, reset, get, names, size, or isbound} NONE
        error {tsv::array bind z x} {bad option "bind": must be set, reset, get, names, size, or isbound} NONE -note {ztcl has no storage handlers.}
        error {tsv::array set z {k1}} {list must have an even number of elements} NONE
        error {tsv::array size z x} {wrong # args: should be "tsv::array size array"} {TCL WRONGARGS}
    }

    subcommand lock {
        synopsis {tsv::lock ARRAY ARG ?ARG ...?}
        summary {Runs a script while the calling thread holds the lock of a shared array.}
        description {
            The command `tsv::lock` locks ARRAY, runs the script, and unlocks the array, also after an error. Two or more ARG words are joined with spaces into one script, as `eval` does. The lock is recursive for its thread, so each `tsv` command of the script on that array runs in the same lock, and no other thread sees the array between two of those commands. The array does not need to exist.
        }
        returns {The result of the script.}
        see {{thread eval} {thread mutex}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ARG {
            type script
            repeats
            summary {The script, or words that form it.}
        }
        example {
            tsv::set acct a 10
            tsv::lock acct {
                set v [tsv::get acct a]
                tsv::set acct a [expr {$v - 3}]
            }
        } 7 -note {The read and the write are one step for the other threads.}
        example {tsv::lock z tsv::set z k v} v
        error {tsv::lock z} {wrong # args: should be "tsv::lock array arg ?arg...?"} {TCL WRONGARGS}
        error {tsv::lock z {error inner}} inner NONE
    }

    subcommand keylset {
        synopsis {tsv::keylset ARRAY ELEMENT KEY VALUE ?KEY VALUE ...?}
        summary {Sets keys of a keyed list in a shared array.}
        description {
            The command `tsv::keylset` sets each KEY of the keyed list in the element to its VALUE. A keyed list is a list of pairs of a key and a value, such as `{name Ann} {age 30}`. A KEY with dots, such as `a.b`, is a path: the value of `a` is a keyed list with the key `b`. An element that does not exist starts as an empty keyed list.
        }
        returns {An empty string.}
        see {{tsv keylget} {tsv keylkeys} {tsv keyldel} dict}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument KEY {
            type {key, or a path of keys with dots}
            summary {The key to set.}
        }
        argument VALUE {
            type string
            summary {The value of the key.}
        }
        example {
            tsv::keylset k e name Ann
            tsv::keylset k e age 30 city Paris
            tsv::get k e
        } {{name Ann} {age 30} {city Paris}}
        example {
            tsv::keylset k e2 a.b 1
            tsv::get k e2
        } {{a {{b 1}}}}
        error {tsv::keylset} {wrong # args: should be "tsv::keylset array key ?args?"} {TCL WRONGARGS}
        error {tsv::keylset k e x} {wrong # args: should be "tsv::keylset k e key value ?key value ...?"} {TCL WRONGARGS}
    }

    subcommand keylget {
        synopsis {tsv::keylget ARRAY ELEMENT ?KEY? ?VARNAME?}
        summary {Gives the value of a key of a keyed list in a shared array.}
        description {
            The command `tsv::keylget` gives the value of KEY in the keyed list of the element. A KEY with dots is a path. With VARNAME, it gives 1 and puts the value in the variable when the key exists, and gives 0 when it does not. With no KEY, it gives the keys of the top level, as `tsv::keylkeys` does.
        }
        returns {The value, 1 or 0 with VARNAME, or a list of keys with no KEY.}
        see {{tsv keylset} {tsv keylkeys}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument KEY {
            type {key, or a path of keys with dots}
            optional
            summary {The key to read.}
        }
        argument VARNAME {
            type {variable name}
            optional
            summary {The variable for the value.}
        }
        example {
            tsv::keylset k e name Ann a.b 1
            tsv::keylget k e name
        } Ann
        example {
            tsv::keylset k e name Ann a.b 1
            tsv::keylget k e a.b
        } 1
        example {
            tsv::keylset k e name Ann
            list [tsv::keylget k e name v] $v [tsv::keylget k e nope w]
        } {1 Ann 0}
        example {
            tsv::keylset k e3 name Ann age 30
            tsv::keylget k e3
        } {name age}
        error {
            tsv::keylset k e name Ann
            tsv::keylget k e nope
        } {key "nope" not found} NONE
        error {tsv::keylget nope e name} {"nope" is not a thread shared array} NONE
    }

    subcommand keylkeys {
        synopsis {tsv::keylkeys ARRAY ELEMENT ?KEY?}
        summary {Gives the keys of a keyed list in a shared array.}
        description {The command `tsv::keylkeys` gives the keys of the top level of the keyed list in the element, or the keys of the keyed list that is the value of KEY.}
        returns {A list of keys.}
        see {{tsv keylget} {tsv keylset}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument KEY {
            type {key, or a path of keys with dots}
            optional
            summary {The key whose value has the keys.}
        }
        example {
            tsv::keylset k e name Ann a.b 1
            tsv::keylkeys k e
        } {name a}
        example {
            tsv::keylset k e name Ann a.b 1
            tsv::keylkeys k e a
        } b
        error {
            tsv::keylset k e name Ann
            tsv::keylkeys k e nope
        } {key "nope" not found} NONE
        error {tsv::keylkeys k} {wrong # args: should be "tsv::keylkeys array key ?args?"} {TCL WRONGARGS}
    }

    subcommand keyldel {
        synopsis {tsv::keyldel ARRAY ELEMENT KEY ?KEY ...?}
        summary {Removes keys of a keyed list in a shared array.}
        description {The command `tsv::keyldel` removes each KEY and its value from the keyed list in the element. A key that does not exist is an error.}
        returns {An empty string.}
        see {{tsv keylset} {tsv keylget}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        argument KEY {
            type {key, or a path of keys with dots}
            repeats
            summary {A key to remove.}
        }
        example {
            tsv::keylset k e name Ann age 30
            tsv::keyldel k e age
            tsv::get k e
        } {{name Ann}}
        error {
            tsv::keylset k e name Ann
            tsv::keyldel k e nope
        } {key "nope" not found} NONE
        error {
            tsv::keylset k e name Ann
            tsv::keyldel k e
        } {wrong # args: should be "tsv::keyldel k e key ?key ...?"} {TCL WRONGARGS}
    }

    subcommand object {
        synopsis {tsv::object ARRAY ELEMENT}
        summary {Gives a command that runs the tsv commands on one element.}
        description {
            The command `tsv::object` gives the name of a new command, such as `::tsv::obj0x0`, for the element ELEMENT of ARRAY. A call `CMD NAME ?ARG ...?` runs `tsv::NAME ARRAY ELEMENT ?ARG ...?`, so `$o set 5` is `tsv::set ARRAY ELEMENT 5`. The element does not need to exist.
        }
        returns {The name of the new command.}
        see {{tsv set} {tsv get}}
        argument ARRAY {
            type {array name}
            summary {The name of the shared array.}
        }
        argument ELEMENT {
            type string
            summary {The name of the element.}
        }
        example {tsv::object o el} ::tsv::obj0x0
        example {
            set o [tsv::object o el]
            $o set 5
            $o incr 2
        } 7
        example {
            set o [tsv::object o el]
            $o set {1 2}
            list [$o llength] [$o lindex 0] [$o exists]
        } {2 1 1}
        error {tsv::object a} {wrong # args: should be "tsv::object array key ?args?"} {TCL WRONGARGS}
        error {
            set o [tsv::object o el]
            $o bogus
        } {invalid command name "bogus"} NONE
    }

    subcommand handlers {
        synopsis {tsv::handlers}
        summary {Gives the names of the storage handlers, which ztcl does not have.}
        description {The command `tsv::handlers` gives the names of the persistent storage handlers of `tsv::array bind`. ztcl has none, so the list is empty.}
        returns {An empty list.}
        see {{tsv array}}
        example {tsv::handlers} {}
        error {tsv::handlers x} {wrong # args: should be "tsv::handlers"} {TCL WRONGARGS}
    }
}
