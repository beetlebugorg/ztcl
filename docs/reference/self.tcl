# The command reference: self. The format is in
# docs/dev/reference-format.md.

command self {
    area objects
    since 1.0.0-beta.1
    synopsis {self ?SUBCOMMAND?}
    summary {In a method, gives facts about the call: the object, the class, the method, and the chain.}
    description {
        Gives a fact about the running method. With no SUBCOMMAND it gives the full name of the object, as `self object` does. A unique prefix of a SUBCOMMAND is the subcommand.

        `self` works only in the code of a method, a constructor, a destructor, or a filter. A call at the top level or in a proc is an error with the code `TCL OO CONTEXT_REQUIRED`.

        The examples of each page run in order in one interpreter.
    }
    returns {The fact of the subcommand.}
    names oo::Helpers::self
    see {my next {info object} {info class}}
    difference {After a `rename` of the command of an object, `self` and `self object` give the old name in ztcl. Tcl gives the new name.}
    difference {Outside a method, Tcl gives `invalid command name "self"`, since `self` is a command only in the code of a method.}
    difference {The `-errorcode` of an unknown subcommand is `TCL LOOKUP INDEX subcommand`, with no name at its end.}
    example {
        oo::class create Pt {method me {} {self}}
        Pt create p
        p me
    } ::p
    example {
        oo::define Pt method m {} {self m}
        p m
    } m -note {A unique prefix of a subcommand is the subcommand: m is method.}
    error {self} {self may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    error {
        oo::define Pt method bad {} {self bogus}
        p bad
    } {bad subcommand "bogus": must be call, caller, class, filter, method, namespace, next, object, or target} {TCL LOOKUP INDEX subcommand}
    error {
        oo::define Pt method bad2 {} {self object extra}
        p bad2
    } {wrong # args: should be "self subcommand"} {TCL WRONGARGS}

    subcommand object {
        synopsis {self object}
        synopsis {self}
        summary {Gives the full name of the object of the running method.}
        description {
            Gives the full name of the object, such as `::p` or `::oo::Obj12`: the name of the command of the object when it was made.
        }
        returns {The full name of the object.}
        see {my {self namespace}}
        example {
            oo::class create Pt {method me {} {self object}}
            Pt create p
            p me
        } ::p
        example {
            set q [Pt new]
            string equal [$q me] $q
        } 1
        error {self object} {self may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    }

    subcommand class {
        synopsis {self class}
        summary {Gives the class that defines the running method.}
        description {
            Gives the full name of the class whose definition has the running method. For a method of a superclass, it is the superclass, and not the class of the object: use `info object class [self]` for that. A method of `oo::objdefine` has no class, and `self class` in it is an error.
        }
        returns {The full name of a class.}
        see {{info object} {oo::define method}}
        example {
            oo::class create Animal {method where {} {self class}}
            oo::class create Dog {superclass Animal}
            [Dog new] where
        } ::Animal
        example {
            oo::define Animal method of {} {info object class [self]}
            [Dog new] of
        } ::Dog
        error {
            oo::object create o
            oo::objdefine o method m {} {self class}
            o m
        } {method not defined by a class} {TCL OO UNMATCHED_CONTEXT}
    }

    subcommand method {
        synopsis {self method}
        summary {Gives the name of the running method.}
        description {
            Gives the name of the running method. In a constructor it is `<constructor>`, and in a destructor `<destructor>`.
        }
        returns {A method name.}
        see {{self target}}
        example {
            oo::class create Job {
                constructor {} {set ::made [self method]}
                method run {} {self method}
            }
            Job create j
            list [j run] $::made
        } {run <constructor>}
        error {self method} {self may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    }

    subcommand namespace {
        synopsis {self namespace}
        summary {Gives the namespace of the object of the running method.}
        description {
            Gives the full name of the namespace of the object. The variables of the object are in it, and so is its command `my`. It is the same as `info object namespace [self]`.
        }
        returns {A namespace name.}
        see {{self object} {info object}}
        example {
            oo::class create Box {method ns {} {self namespace}}
            Box create b
            string equal [b ns] [info object namespace b]
        } 1
        example {string match ::oo::Obj* [b ns]} 1
        error {self namespace} {self may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    }

    subcommand next {
        synopsis {self next}
        summary {Gives the method that next calls from here, or an empty string.}
        description {
            Gives a list of two elements: the class or the object that defines the next method of the chain, and the name of that method. It is the method that `next` calls from here. At the end of the chain it gives an empty string, and `next` there is an error.
        }
        returns {A list of a class and a method name, or an empty string.}
        see {next {self call}}
        example {
            oo::class create P {method who {} {return P}}
            oo::class create K {superclass P; method who {} {self next}}
            [K new] who
        } {::P who}
        example {
            oo::define P method last {} {self next}
            [K new] last
        } {}
        error {self next} {self may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    }

    subcommand call {
        synopsis {self call}
        summary {Gives the chain of the running call and the place of the running method in it.}
        description {
            Gives a list of two elements. The first is the chain of the call: a list with an element for each method that `next` can reach, in order. Each element is a list of four words: `method` or `filter`, the method name, the class or the object that defines it, and `method` for a method of `method`. The second element is the index in the chain of the running method, from 0.
        }
        returns {A list of the chain and an index.}
        see {{self next} next {info object}}
        example {
            oo::class create P {method who {} {return P}}
            oo::class create K {superclass P; method who {} {self call}}
            [K new] who
        } {{{method who ::K method} {method who ::P method}} 0}
        error {self call} {self may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    }

    subcommand caller {
        synopsis {self caller}
        summary {Gives the object, the class, and the method that called the running method.}
        description {
            Gives a list of three elements for the method that called this one: the class that defines it, the full name of its object, and its name. The caller must be a method: a call from the top level or from a proc is an error.
        }
        returns {A list of a class, an object, and a method name.}
        see {{self object} {self method}}
        example {
            oo::class create Clerk {method ask {} {self caller}}
            oo::class create Boss {method order {c} {$c ask}}
            Clerk create c
            Boss create b
            b order c
        } {::Boss ::b order}
        error {c ask} {caller is not an object} {TCL OO CONTEXT_REQUIRED}
    }

    subcommand filter {
        synopsis {self filter}
        summary {In a filter, gives the filter that runs.}
        description {
            In a method that runs as a filter, gives a list of three elements: the class or the object that has the filter, `class` or `object`, and the name of the filter method. Outside a filter it is an error.
        }
        returns {A list of a class or an object, a kind, and a method name.}
        see {{self target} {oo::define filter}}
        example {
            oo::class create Shop {
                method buy {} {return milk}
                method Log {} {list [self filter] [next]}
                filter Log
            }
            [Shop new] buy
        } {{::Shop class Log} milk}
        error {
            oo::define Shop method plain {} {self filter}
            oo::define Shop filter
            [Shop new] plain
        } {not inside a filtering context} {TCL OO UNMATCHED_CONTEXT}
    }

    subcommand target {
        synopsis {self target}
        summary {In a filter, gives the method that the filter wraps.}
        description {
            In a method that runs as a filter, gives a list of two elements: the class or the object that defines the method of the call, and the name of that method. A filter uses it to act only on some methods. Outside a filter it is an error.
        }
        returns {A list of a class or an object and a method name.}
        see {{self filter} {oo::define filter}}
        example {
            oo::class create Shop {
                method buy {} {return milk}
                method Log {} {list [self target] [next]}
                filter Log
            }
            [Shop new] buy
        } {{::Shop buy} milk}
        error {
            oo::define Shop method plain {} {self target}
            oo::define Shop filter
            [Shop new] plain
        } {not inside a filtering context} {TCL OO UNMATCHED_CONTEXT}
    }
}
