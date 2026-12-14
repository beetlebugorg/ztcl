# The command reference: oo::objdefine. The format is in
# docs/dev/reference-format.md.

command oo::objdefine {
    area objects
    since 1.0.0-beta.1
    synopsis {oo::objdefine OBJECT DEFINITION}
    synopsis {oo::objdefine OBJECT WORD ?ARG ...?}
    summary {Changes the definition of one object: its own methods, variables, mixins, and class.}
    description {
        Changes the object OBJECT and no other object. With one argument after OBJECT, the argument is a script of definition words. With more arguments, the first one is a definition word and the others are its arguments.

        The definition words are `method`, `forward`, `variable`, `mixin`, `filter`, `export`, `unexport`, `deletemethod`, `renamemethod`, and `class`. They work as the words of `oo::define` of the same name, for the one object. A method of the object comes before the method of the same name of its class in the chain of a call, so `next` in it calls the method of the class. `class` changes the class of the object.

        OBJECT can be a class: a method of a class object is a method of the class, such as `CLASS make`, and its instances do not have it. `oo::define CLASS self` does the same.

        `mixin` and `filter` replace their list, and `variable` adds to its list. The words `-append`, `-set`, and `-clear` before the values choose the change, as for `oo::define`.

        In the 9.1 mode, `oo::objdefine OBJECT self` gives the name of OBJECT as a command. The 8.6 mode has no word `self` for `oo::objdefine`.

        The examples of each page run in order in one interpreter.
    }
    returns {The result of the last definition word: an empty string for most words.}
    names {oo::objdefine::class oo::objdefine::deletemethod oo::objdefine::export oo::objdefine::filter oo::objdefine::forward oo::objdefine::method oo::objdefine::mixin oo::objdefine::private oo::objdefine::renamemethod oo::objdefine::self oo::objdefine::unexport oo::objdefine::variable}
    see {oo::define oo::class {oo::define self} my next}
    difference {Tcl 9.1 has the definition words `private` and `self`, and the slot operations `-prepend` and `-remove`. The 9.1 mode of ztcl, the default, has them too, and `private` works as `oo::define CLASS private` on the object itself. The 8.6 mode has the words and the slot operations of Tcl 8.6 only.}
    difference {The differences of the words of `oo::define` from Tcl 8.6 are also the ones of `oo::objdefine`: `export` and `unexport` accept no METHOD.}
    example {
        oo::class create Pet {method speak {} {return "..."}}
        Pet create rex
        oo::objdefine rex method speak {} {return woof}
        rex speak
    } woof
    example {[Pet new] speak} ... -note {The other instances of the class do not change.}
    example {
        oo::objdefine rex {
            method sit {} {return sits}
            method roll {} {return rolls}
        }
        list [rex sit] [rex roll]
    } {sits rolls}
    example {
        oo::object create plain
        oo::objdefine plain method hi {} {return hi}
        plain hi
    } hi
    error {oo::objdefine nope method x {} {}} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
    error {oo::objdefine rex} {wrong # args: should be "oo::objdefine objectName arg ?arg ...?"} {TCL WRONGARGS}
    error {oo::objdefine rex bogus} {invalid command name "bogus"} {TCL LOOKUP COMMAND bogus}

    subcommand method {
        synopsis {oo::objdefine OBJECT method NAME ARGS BODY}
        summary {Adds a method to one object, or replaces one.}
        description {
            Adds the method NAME to OBJECT only. A call `OBJECT NAME ?ARG ...?` runs BODY in the object with the ARG words bound to ARGS, as for a proc. A method of the object comes before the method of the same name of its class, and `next` in BODY calls the method of the class.

            The rule of export is the one of `oo::define method`: a NAME that starts with a lowercase letter is exported.
        }
        returns {An empty string.}
        see {{oo::define method} next}
        argument NAME {
            type {method name}
            summary {The name of the method.}
        }
        argument ARGS {
            type {argument list}
            summary {The arguments of the method, as for `proc`.}
        }
        argument BODY {
            type script
            summary {The code of the method.}
        }
        example {
            oo::class create Pet {method speak {} {return "..."}}
            Pet create rex
            oo::objdefine rex method speak {} {return "woof [next]"}
            rex speak
        } {woof ...}
        example {info object methods rex} speak
        example {
            oo::objdefine Pet method count {} {return 1}
            Pet count
        } 1 -note {A method of a class object is a method of the class, and its instances do not have it.}
        error {[Pet new] count} {unknown method "count": must be destroy or speak} {TCL LOOKUP METHOD count}
        error {oo::objdefine rex method} {wrong # args: should be "method name args body"} {TCL WRONGARGS} -tcl 8.6
        error {oo::objdefine rex method} {wrong # args: should be "method name ?option? args body"} {TCL WRONGARGS} -tcl 9.1
    }

    subcommand forward {
        synopsis {oo::objdefine OBJECT forward NAME COMMAND ?ARG ...?}
        summary {Adds a method to one object that runs a command with the words of the call after its own.}
        description {
            Adds the method NAME to OBJECT only. A call `OBJECT NAME ?WORD ...?` runs COMMAND with each ARG and then each WORD, and gives its result, as `oo::define forward` does.
        }
        returns {An empty string.}
        see {{oo::define forward}}
        argument NAME {
            type {method name}
            summary {The name of the method.}
        }
        argument COMMAND {
            type {command name}
            summary {The command that the method runs.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {A word that goes before the words of the call.}
        }
        example {
            oo::object create t
            oo::objdefine t forward up string toupper
            t up abc
        } ABC
        example {
            oo::objdefine t forward tag list item
            t tag milk
        } {item milk}
        error {oo::objdefine t forward} {wrong # args: should be "forward name cmdName ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand variable {
        synopsis {oo::objdefine OBJECT variable ?-append|-set|-clear? ?NAME ...?}
        summary {Declares variables that the methods of one object see with no declaration.}
        description {
            Adds each NAME to the list of variables of the methods of OBJECT, as `oo::define variable` does for a class. The declaration is for the methods that `oo::objdefine` gives the object, and not for the methods of its class.

            With no option the names go at the end of the list, `-set` replaces the list, and `-clear` empties it.
        }
        returns {An empty string.}
        see {{oo::define variable} my}
        argument NAME {
            type {variable name}
            optional
            repeats
            summary {A variable of the object.}
        }
        example {
            oo::object create c
            oo::objdefine c {
                variable n
                method inc {} {incr n}
            }
            c inc
            c inc
        } 2
        example {
            oo::objdefine c variable total
            info object variables c
        } {n total}
        example {
            oo::objdefine c variable -set n
            info object variables c
        } n
        example {
            oo::objdefine c variable -clear
            info object variables c
        } {}
        error {oo::objdefine c variable a::b} {invalid declared variable name "a::b": must not contain namespace separators} {TCL OO BAD_DECLVAR}
        option -append {
            type {flag}
            summary {Adds the NAME words at the end of the list of variables.}
        }
        option -set {
            type {flag}
            summary {Replaces the list of variables with the NAME words.}
        }
        option -clear {
            type {flag}
            summary {Empties the list of variables.}
        }
    }

    subcommand mixin {
        synopsis {oo::objdefine OBJECT mixin ?-append|-set|-clear? ?MIXIN ...?}
        summary {Sets the classes whose methods come first for one object.}
        description {
            Sets the mixins of OBJECT to the MIXIN classes. A method of a mixin comes before the methods of the object and of its class in the chain of a call, so it can wrap them with `next`.

            With no option the list is replaced, and with no MIXIN the object has no mixin. `-append` adds MIXIN classes after the ones of the object, and `-clear` removes each mixin.
        }
        returns {An empty string.}
        see {{oo::define mixin} next}
        argument MIXIN {
            type {class name}
            optional
            repeats
            summary {A class to mix in.}
        }
        example {
            oo::class create Loud {method speak {} {return "[string toupper [next]]!"}}
            oo::class create Pet {method speak {} {return woof}}
            Pet create rex
            oo::objdefine rex mixin Loud
            rex speak
        } WOOF!
        example {info object mixins rex} ::Loud
        example {[Pet new] speak} woof
        example {
            oo::objdefine rex mixin -clear
            rex speak
        } woof
        error {oo::objdefine rex mixin nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
        option -append {
            type {flag}
            summary {Adds the MIXIN classes after the mixins of the object.}
        }
        option -set {
            type {flag}
            summary {Replaces the mixins of the object with the MIXIN classes.}
        }
        option -clear {
            type {flag}
            summary {Removes each mixin.}
        }
    }

    subcommand filter {
        synopsis {oo::objdefine OBJECT filter ?-append|-set|-clear? ?METHOD ...?}
        summary {Sets the methods that run around each call of a method of one object.}
        description {
            Sets the filters of OBJECT to the METHOD names. A filter runs in place of each method that a script calls on the object, and calls `next` to run the method of the call, as for `oo::define filter`.

            With no option the METHOD names go at the end of the list, and with no METHOD the list stays. `-set` replaces the list, and `-clear` removes each filter.
        }
        returns {An empty string.}
        see {{oo::define filter} next self}
        argument METHOD {
            type {method name}
            optional
            repeats
            summary {A method that runs as a filter.}
        }
        example {
            oo::class create Shop {method buy {item} {return "bought $item"}}
            Shop create s
            oo::objdefine s {
                method Log {args} {return "<[next {*}$args]>"}
                filter Log
            }
            s buy milk
        } {<bought milk>}
        example {info object filters s} Log
        example {
            oo::objdefine s filter -clear
            s buy milk
        } {bought milk}
        error {
            oo::objdefine s filter Log
            s nope
        } {unknown method "nope": must be buy or destroy} {TCL LOOKUP METHOD nope}
        option -append {
            type {flag}
            summary {Adds the METHOD names at the end of the list of filters.}
        }
        option -set {
            type {flag}
            summary {Replaces the list of filters with the METHOD names.}
        }
        option -clear {
            type {flag}
            summary {Removes each filter.}
        }
    }

    subcommand export {
        synopsis {oo::objdefine OBJECT export ?METHOD ...?}
        summary {Makes methods of one object callable by each script.}
        description {
            Exports each METHOD for OBJECT: a script can call it as `OBJECT METHOD`. It also exports a method of the class for this object only. A METHOD that does not exist gives no error.
        }
        returns {An empty string.}
        see {{oo::objdefine unexport} {oo::define export}}
        argument METHOD {
            type {method name}
            optional
            repeats
            summary {A method to export.}
        }
        example {
            oo::object create b
            oo::objdefine b method Show {} {return shown}
            oo::objdefine b export Show
            b Show
        } shown
        error {
            oo::objdefine b method Hide {} {return h}
            b Hide
        } {unknown method "Hide": must be Show or destroy} {TCL LOOKUP METHOD Hide}
    }

    subcommand unexport {
        synopsis {oo::objdefine OBJECT unexport ?METHOD ...?}
        summary {Makes methods of one object callable only with my.}
        description {
            Makes each METHOD private for OBJECT: only `my` in a method of the object can call it. It also works on a method of the class, for this object only. A METHOD that does not exist gives no error.
        }
        returns {An empty string.}
        see {{oo::objdefine export} my}
        argument METHOD {
            type {method name}
            optional
            repeats
            summary {A method to make private.}
        }
        example {
            oo::class create Acct {method sum {} {return 42}}
            Acct create a
            oo::objdefine a unexport sum
            oo::objdefine a method total {} {my sum}
            a total
        } 42
        example {[Acct new] sum} 42 -note {The other instances keep the export.}
        error {a sum} {unknown method "sum": must be destroy or total} {TCL LOOKUP METHOD sum}
    }

    subcommand deletemethod {
        synopsis {oo::objdefine OBJECT deletemethod METHOD ?METHOD ...?}
        summary {Removes methods of one object.}
        description {
            Removes each METHOD that `oo::objdefine` gave OBJECT. A method of the class stays. A METHOD that the object does not define is an error.
        }
        returns {An empty string.}
        see {{oo::define deletemethod}}
        argument METHOD {
            type {method name}
            repeats
            summary {A method of the object.}
        }
        example {
            oo::object create b
            oo::objdefine b {method a {} {}; method c {} {}}
            oo::objdefine b deletemethod a
            info object methods b
        } c
        error {oo::objdefine b deletemethod nope} {method nope does not exist} {TCL LOOKUP METHOD nope}
        error {oo::objdefine b deletemethod} {wrong # args: should be "deletemethod name ?name ...?"} {TCL WRONGARGS}
    }

    subcommand renamemethod {
        synopsis {oo::objdefine OBJECT renamemethod OLD NEW}
        summary {Gives a method of one object a new name.}
        description {
            Renames the method OLD that `oo::objdefine` gave OBJECT to NEW. NEW cannot be the name of a method of the object.
        }
        returns {An empty string.}
        see {{oo::define renamemethod}}
        argument OLD {
            type {method name}
            summary {The name of a method of the object.}
        }
        argument NEW {
            type {method name}
            summary {The new name.}
        }
        example {
            oo::object create b
            oo::objdefine b method get {} {return got}
            oo::objdefine b renamemethod get fetch
            b fetch
        } got
        error {oo::objdefine b renamemethod nope x} {method nope does not exist} {TCL LOOKUP METHOD nope}
        error {oo::objdefine b renamemethod fetch fetch} {method called fetch already exists} {TCL OO RENAME_OVER}
    }

    subcommand class {
        synopsis {oo::objdefine OBJECT class CLASS}
        summary {Changes the class of one object.}
        description {
            Makes OBJECT an instance of CLASS. The object keeps its variables, its namespace, and the methods that `oo::objdefine` gave it, and from then on it has the methods of CLASS in place of the ones of its old class. No constructor and no destructor runs.
        }
        returns {An empty string.}
        see {{info object} oo::class}
        argument CLASS {
            type {class name}
            summary {The new class of the object.}
        }
        example {
            oo::class create Cat {method speak {} {return meow}}
            oo::class create Dog {method speak {} {return woof}}
            Cat create pet
            oo::objdefine pet class Dog
            list [pet speak] [info object class pet]
        } {woof ::Dog}
        error {oo::objdefine pet class nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
        error {oo::objdefine pet class} {wrong # args: should be "class className"} {TCL WRONGARGS}
    }
}
