# The command reference: oo::define. The format is in
# docs/dev/reference-format.md.

command oo::define {
    area objects
    since 1.0.0-beta.1
    synopsis {oo::define CLASS DEFINITION}
    synopsis {oo::define CLASS WORD ?ARG ...?}
    summary {Changes the definition of a class: its methods, variables, and parent classes.}
    description {
        Changes the class CLASS. With one argument after CLASS, the argument is a script of definition words, and each command of it changes the class. With more arguments, the first one is a definition word and the others are its arguments. `oo::class create NAME DEFINITION` runs its DEFINITION in the same way.

        A change goes to each instance of the class, and to each instance of each subclass, at once: an object that exists gets a new method at its next call.

        The definition words are `constructor`, `destructor`, `method`, `forward`, `variable`, `superclass`, `mixin`, `filter`, `export`, `unexport`, `deletemethod`, `renamemethod`, and `self`. A definition word exists only in a definition script, so a command such as `method` at the top level is an unknown command. An error in a definition script stops the script, and the changes before the error stay.

        `superclass`, `mixin`, `filter`, and `variable` are slots: objects of the class `oo::Slot`, such as `oo::define::superclass`. `superclass` and `mixin` replace their list, and `filter` and `variable` add to their list. The words `-append`, `-set`, and `-clear` before the values choose the change: `-append` adds the values at the end, `-set` replaces the list, and `-clear` empties it. A class of a script can have `oo::Slot` as its superclass, with the methods `Get` and `Set` of its own list.

        In the 9.1 mode, `classmethod NAME ?ARGS BODY?` adds a method NAME to the class object itself, so `CLASS NAME` calls it. With no ARGS and BODY it only exports an existing method of the class object. `initialise SCRIPT` runs SCRIPT once, with the class as `self`, in the namespace of the class object. `initialize` is the same word with the other spelling. A slot also takes `-prepend`, `-remove`, and `-appendifnew` before its values. `method` takes `-export`, `-private`, or `-unexport` before its name.

        In the 9.1 mode, `definitionnamespace ?KIND? NAMESPACE` (TIP 524) names the namespace whose commands are the definition words of the instances of CLASS: `oo::define` of an instance that is a class runs its words there with KIND `-class`, the default, and `oo::objdefine` of an instance runs them there with KIND `-instance`. The namespace of a mixin or a superclass counts as in a method chain, and the commands of `::oo::define` are not words there. An empty NAMESPACE removes the namespace of the kind, and the namespaces of `oo::class` and `oo::object` cannot change. `oo::objdefine` of an object that is a class always uses `::oo::objdefine`, as tclsh 9.1 does.

        The examples of each page run in order in one interpreter.
    }
    returns {The result of the last definition word: an empty string for most words.}
    names {oo::define::classmethod oo::define::constructor oo::define::definitionnamespace oo::define::deletemethod oo::define::destructor oo::define::export oo::define::filter oo::define::forward oo::define::initialise oo::define::initialize oo::define::method oo::define::mixin oo::define::private oo::define::renamemethod oo::define::self oo::define::superclass oo::define::unexport oo::define::variable}
    see {oo::class oo::objdefine my next self}
    difference {The 8.6 mode has only the words and the slot operations of Tcl 8.6, with no `private`.}
    example {
        oo::class create A
        oo::define A method hi {} {return hi}
        [A new] hi
    } hi
    example {
        oo::define A {
            method one {} {return 1}
            method two {} {return 2}
        }
        set a [A new]
        list [$a one] [$a two]
    } {1 2}
    example {
        oo::define A method hi {} {return hello}
        $a hi
    } hello -note {The object that exists gets the new method.}
    error {oo::define nosuch method x {} {}} {nosuch does not refer to an object} {TCL LOOKUP OBJECT nosuch}
    error {oo::define A} {wrong # args: should be "oo::define className arg ?arg ...?"} {TCL WRONGARGS}
    error {oo::define A bogus} {invalid command name "bogus"} {TCL LOOKUP COMMAND bogus}
    error {
        oo::object create plain
        oo::define plain method x {} {}
    } {plain does not refer to a class} {TCL LOOKUP CLASS plain} -note {plain is an object and not a class: use oo::objdefine.}

    subcommand constructor {
        synopsis {oo::define CLASS constructor ARGS BODY}
        summary {Sets the code that runs when an instance of the class is made.}
        description {
            Sets the constructor of CLASS. `CLASS create NAME ?ARG ...?` and `CLASS new ?ARG ...?` run BODY in the new object with the ARG words bound to ARGS, as for a proc: a default value is `{name value}`, and the last name `args` gets the rest. The result of BODY is not used.

            A constructor of a subclass runs in place of the one of its superclass. Call `next` in BODY to run the constructor of the superclass. An error in BODY removes the new object, and `create` or `new` gives the error. A new `constructor` replaces the old one, and an empty BODY removes the constructor.
        }
        returns {An empty string.}
        see {{oo::define destructor} next {oo::class create}}
        argument ARGS {
            type {argument list}
            summary {The arguments of the constructor, as for `proc`.}
        }
        argument BODY {
            type script
            summary {The code of the constructor.}
        }
        example {
            oo::class create Pt {
                variable x y
                constructor {a {b 0}} {set x $a; set y $b}
                method xy {} {list $x $y}
            }
            [Pt new 3] xy
        } {3 0}
        example {
            oo::class create Pt3 {
                superclass Pt
                variable z
                constructor {a b c} {next $a $b; set z $c}
                method z {} {set z}
            }
            set p [Pt3 new 1 2 3]
            list [$p xy] [$p z]
        } {{1 2} 3}
        example {
            oo::define Pt constructor {} {}
            info class constructor Pt
        } {} -note {An empty body removes the constructor.}
        error {Pt3 new 1} {wrong # args: should be "Pt3 new a b c"} {TCL WRONGARGS}
        error {oo::define Pt constructor} {wrong # args: should be "constructor arguments body"} {TCL WRONGARGS}
        error {oo::define Pt constructor {} {} extra} {wrong # args: should be "oo::define Pt constructor arguments body"} {TCL WRONGARGS}
    }

    subcommand destructor {
        synopsis {oo::define CLASS destructor BODY}
        summary {Sets the code that runs when an instance of the class is removed.}
        description {
            Sets the destructor of CLASS. BODY runs in the object when the object is destroyed: by its method `destroy`, by a rename of its command to the empty string, or by the deletion of its namespace. Call `next` in BODY to run the destructor of the superclass.

            `destroy` gives the result of BODY. When BODY gives an error, `destroy` gives that error, and the object is removed all the same. A new `destructor` replaces the old one, and an empty BODY removes the destructor.
        }
        returns {An empty string.}
        see {{oo::define constructor} {oo::class create}}
        argument BODY {
            type script
            summary {The code of the destructor.}
        }
        example {
            oo::class create Job {destructor {puts "done [self]"}}
            Job create j
            j destroy
        } {} -output "done ::j\n"
        example {
            Job create k
            rename k {}
        } {} -output "done ::k\n"
        example {
            oo::class create Bad {destructor {error oops}}
            Bad create b
            catch {b destroy} msg
            list $msg [info commands b]
        } {oops {}} -note {The object is gone after an error of its destructor.}
        error {oo::define Job destructor} {wrong # args: should be "destructor body"} {TCL WRONGARGS}
        error {oo::define Job destructor {} x} {wrong # args: should be "oo::define Job destructor body"} {TCL WRONGARGS}
    }

    subcommand method {
        synopsis {oo::define CLASS method NAME ARGS BODY}
        summary {Adds a method to the class, or replaces one.}
        description {
            Adds the method NAME to CLASS, or replaces the method of that name. A call `OBJECT NAME ?ARG ...?` runs BODY in the object with the ARG words bound to ARGS, as for a proc, and gives the result of BODY.

            BODY runs in the namespace of the object. It sees the variables of `variable` of the class with no declaration, and `my`, `self`, and `next` work in it.

            A NAME that starts with a lowercase letter is exported: each script can call it. Each other NAME is private to the object, and only `my` can call it. `export` and `unexport` change this.
        }
        returns {An empty string.}
        see {{oo::define forward} {oo::define export} {oo::objdefine method} my}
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
            oo::class create Calc
            oo::define Calc method add {a b} {expr {$a + $b}}
            Calc create c
            c add 2 3
        } 5
        example {
            oo::define Calc method sum {args} {tcl::mathop::+ {*}$args}
            c sum 1 2 3 4
        } 10
        example {
            oo::define Calc method Twice {x} {expr {$x * 2}}
            oo::define Calc method quad {x} {my Twice [my Twice $x]}
            c quad 3
        } 12 -note {A method with a capital letter is private: only my calls it.}
        error {c Twice 3} {unknown method "Twice": must be add, destroy, quad or sum} {TCL LOOKUP METHOD Twice}
        error {c add 1} {wrong # args: should be "c add a b"} {TCL WRONGARGS}
        error {oo::define Calc method} {wrong # args: should be "method name args body"} {TCL WRONGARGS} -tcl 8.6
        error {oo::define Calc method} {wrong # args: should be "method name ?option? args body"} {TCL WRONGARGS} -tcl 9.1
        error {oo::define Calc method m x} {wrong # args: should be "oo::define Calc method name args body"} {TCL WRONGARGS} -tcl 8.6
        error {oo::define Calc method m x} {wrong # args: should be "oo::define Calc method name ?option? args body"} {TCL WRONGARGS} -tcl 9.1
    }

    subcommand forward {
        synopsis {oo::define CLASS forward NAME COMMAND ?ARG ...?}
        summary {Adds a method that runs a command with the words of the call after its own.}
        description {
            Adds the method NAME to CLASS. A call `OBJECT NAME ?WORD ...?` runs COMMAND with each ARG and then each WORD, and gives its result. COMMAND is found in the namespace of the object, so `my` as COMMAND calls a method of the same object.

            The rule of export is the same as for `method`: a NAME that starts with a lowercase letter is exported. An unknown COMMAND is an error at the call, and the definition gives no error.
        }
        returns {An empty string.}
        see {{oo::define method} interp}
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
            oo::class create Text
            oo::define Text forward up string toupper
            [Text new] up "buy milk"
        } {BUY MILK}
        example {
            oo::define Text forward pair list first
            [Text new] pair second
        } {first second}
        example {
            oo::define Text method name {} {return text}
            oo::define Text forward label my name
            [Text new] label
        } text
        error {oo::define Text forward} {wrong # args: should be "forward name cmdName ?arg ...?"} {TCL WRONGARGS}
        error {
            oo::define Text forward bad nosuchcmd
            [Text new] bad
        } {invalid command name "nosuchcmd"} {TCL LOOKUP COMMAND nosuchcmd}
    }

    subcommand variable {
        synopsis {oo::define CLASS variable ?-append|-set|-clear? ?NAME ...?}
        summary {Declares variables that each method of the class sees with no declaration.}
        description {
            Adds each NAME to the list of variables of CLASS. A method, the constructor, and the destructor of the class see each such variable of the object with no `my variable`. The variables are those of the object: two objects have two copies.

            With no option, the names go at the end of the list, and a name that is in the list already stays once. `-set` replaces the list, and `-clear` empties it. With no NAME and no option, the list does not change.

            A NAME cannot have `::` or be an element of an array, such as `a(1)`. The declaration is for the methods of CLASS only: a subclass declares its own.
        }
        returns {An empty string.}
        see {{oo::objdefine variable} my variable}
        argument NAME {
            type {variable name}
            optional
            repeats
            summary {A variable of the object.}
        }
        example {
            oo::class create Count {
                variable n
                constructor {} {set n 0}
                method inc {} {incr n}
            }
            Count create c
            c inc
            c inc
        } 2
        example {
            oo::define Count variable step
            oo::define Count variable step total
            info class variables Count
        } {n step total}
        example {
            oo::define Count variable -set n
            info class variables Count
        } n
        example {
            oo::define Count variable -clear
            info class variables Count
        } {}
        error {oo::define Count variable a::b} {invalid declared variable name "a::b": must not contain namespace separators} {TCL OO BAD_DECLVAR}
        error {oo::define Count variable a(1)} {invalid declared variable name "a(1)": must not refer to an array element} {TCL OO BAD_DECLVAR}
        option -append {
            type flag
            summary {Adds the names at the end of the list; the default.}
            description {Adds each NAME at the end of the list of variables. A name that is in the list already stays once. It is the change with no option.}
            example {
                oo::class create V {variable a}
                oo::define V variable -append b a
                info class variables V
            } {a b}
            noerrors {A flag has no value to check.}
        }
        option -set {
            type flag
            summary {Replaces the list of variables with the names.}
            description {The list of variables becomes the NAME words, in order.}
            example {
                oo::class create W {variable a b}
                oo::define W variable -set c
                info class variables W
            } c
            noerrors {A flag has no value to check.}
        }
        option -clear {
            type flag
            summary {Empties the list of variables.}
            description {Removes each variable from the list. The variables of the objects stay, and a method then needs `my variable` to see them.}
            example {
                oo::class create X {variable a b}
                oo::define X variable -clear
                info class variables X
            } {}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand superclass {
        synopsis {oo::define CLASS superclass ?-append|-set|-clear? ?PARENT ...?}
        summary {Sets the parent classes of the class.}
        description {
            Sets the superclasses of CLASS to the PARENT classes, in order. An instance of CLASS gets each method of each parent, and a method of CLASS of the same name comes first in the chain of the call: `next` calls the one of the parent.

            With no PARENT, or with `-clear`, the superclass is `oo::object`. `-append` adds the PARENT classes after the ones of CLASS, and `-set` is the change with no option. A PARENT that is CLASS or one of its subclasses, and a PARENT twice in the list, are errors.
        }
        returns {An empty string.}
        see {{oo::define mixin} next {info class}}
        argument PARENT {
            type {class name}
            optional
            repeats
            summary {A parent class.}
        }
        example {
            oo::class create Animal {method speak {} {return "..."}; method name {} {return animal}}
            oo::class create Dog {superclass Animal; method speak {} {return woof}}
            Dog create d
            list [d speak] [d name]
        } {woof animal}
        example {info class superclasses Dog} ::Animal
        example {
            oo::class create Pet
            oo::define Dog superclass -append Pet
            info class superclasses Dog
        } {::Animal ::Pet}
        example {
            oo::define Dog superclass
            info class superclasses Dog
        } ::oo::object
        error {oo::define Dog superclass Dog} {attempt to form circular dependency graph} {TCL OO CIRCULARITY}
        error {oo::define Dog superclass Pet Pet} {class should only be a direct superclass once} {TCL OO REPETITIOUS}
        error {oo::define Dog superclass nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
        option -append {
            type flag
            summary {Adds the classes after the superclasses of the class.}
            description {Adds each PARENT at the end of the list of superclasses.}
            example {
                oo::class create SA
                oo::class create SB
                oo::class create SC {superclass SA}
                oo::define SC superclass -append SB
                info class superclasses SC
            } {::SA ::SB}
            error {
                oo::class create SD
                oo::define SD superclass -append oo::object
            } {class should only be a direct superclass once} {TCL OO REPETITIOUS}
        }
        option -set {
            type flag
            summary {Replaces the superclasses; the default.}
            description {The superclasses become the PARENT classes. It is the change with no option.}
            example {
                oo::class create TB {superclass SA}
                oo::define TB superclass -set oo::object
                info class superclasses TB
            } ::oo::object
            error {
                oo::class create TE
                oo::define TE superclass -set TE
            } {attempt to form circular dependency graph} {TCL OO CIRCULARITY}
        }
        option -clear {
            type flag
            summary {Sets the superclass to oo::object.}
            description {Removes each superclass. The class then has `oo::object` as its one superclass.}
            example {
                oo::class create UB {superclass SA}
                oo::define UB superclass -clear
                info class superclasses UB
            } ::oo::object
            noerrors {A flag has no value to check.}
        }
    }

    subcommand mixin {
        synopsis {oo::define CLASS mixin ?-append|-set|-clear? ?MIXIN ...?}
        summary {Sets the classes whose methods come before the methods of the class.}
        description {
            Sets the mixins of CLASS to the MIXIN classes. A method of a mixin comes before the method of the same name of CLASS in the chain of a call, so it can wrap that method with `next`. Each instance of CLASS gets the methods of each mixin.

            With no option the list is replaced, and with no MIXIN the class has no mixin. `-append` adds MIXIN classes after the ones of CLASS, and `-clear` removes each mixin. A MIXIN that is CLASS is an error.
        }
        returns {An empty string.}
        see {{oo::define superclass} {oo::objdefine mixin} next}
        argument MIXIN {
            type {class name}
            optional
            repeats
            summary {A class to mix in.}
        }
        example {
            oo::class create Loud {method speak {} {return "[string toupper [next]]!"}}
            oo::class create Dog {method speak {} {return woof}}
            oo::define Dog mixin Loud
            [Dog new] speak
        } WOOF!
        example {info class mixins Dog} ::Loud
        example {
            oo::define Dog mixin
            [Dog new] speak
        } woof
        error {oo::define Dog mixin Dog} {may not mix a class into itself} {TCL OO SELF_MIXIN}
        error {oo::define Dog mixin nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
        option -append {
            type flag
            summary {Adds the classes after the mixins of the class.}
            description {Adds each MIXIN at the end of the list of mixins.}
            example {
                oo::class create M1
                oo::class create M2
                oo::class create MA {mixin M1}
                oo::define MA mixin -append M2
                info class mixins MA
            } {::M1 ::M2}
            error {
                oo::class create MB
                oo::define MB mixin -append MB
            } {may not mix a class into itself} {TCL OO SELF_MIXIN}
        }
        option -set {
            type flag
            summary {Replaces the mixins; the default.}
            description {The mixins become the MIXIN classes. It is the change with no option.}
            example {
                oo::class create MS {mixin M1}
                oo::define MS mixin -set M2
                info class mixins MS
            } ::M2
            error {
                oo::class create MT
                oo::define MT mixin -set nope
            } {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
        }
        option -clear {
            type flag
            summary {Removes each mixin of the class.}
            description {The class has no mixin after it.}
            example {
                oo::class create MC {mixin M1}
                oo::define MC mixin -clear
                info class mixins MC
            } {}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand filter {
        synopsis {oo::define CLASS filter ?-append|-set|-clear? ?METHOD ...?}
        summary {Sets the methods that run around each call of a method of the class.}
        description {
            Sets the filters of CLASS to the METHOD names. A filter is a method of the object that runs in place of each method that a script calls on an instance, before that method. The filter calls `next` to run the method of the call, and can change its arguments and its result. `self target` in a filter gives the class and the name of the method of the call, and `self filter` gives the filter.

            With no option the METHOD names go at the end of the list, and with no METHOD the list stays. `-set` replaces the list, and `-clear` removes each filter. A METHOD that does not exist is in the list, and the call of a method skips it.
        }
        returns {An empty string.}
        see {{oo::objdefine filter} next self}
        argument METHOD {
            type {method name}
            optional
            repeats
            summary {A method that runs as a filter.}
        }
        example {
            oo::class create Shop {
                method buy {item} {return "bought $item"}
                method Log {args} {return "<[next {*}$args]>"}
                filter Log
            }
            [Shop new] buy milk
        } {<bought milk>}
        example {info class filters Shop} Log
        example {
            oo::define Shop filter -clear
            [Shop new] buy milk
        } {bought milk}
        error {
            oo::define Shop filter Log
            [Shop new] nope
        } {unknown method "nope": must be buy or destroy} {TCL LOOKUP METHOD nope}
        option -append {
            type flag
            summary {Adds the methods after the filters of the class.}
            description {Adds each METHOD at the end of the list of filters.}
            example {
                oo::class create FA {filter f}
                oo::define FA filter -append g
                info class filters FA
            } {f g}
            noerrors {Each method name is a valid filter.}
        }
        option -set {
            type flag
            summary {Replaces the filters; the default.}
            description {The filters become the METHOD names. It is the change with no option.}
            example {
                oo::class create FB {filter f}
                oo::define FB filter -set g
                info class filters FB
            } g
            noerrors {Each method name is a valid filter.}
        }
        option -clear {
            type flag
            summary {Removes each filter of the class.}
            description {The class has no filter after it.}
            example {
                oo::class create FC {filter f g}
                oo::define FC filter -clear
                info class filters FC
            } {}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand export {
        synopsis {oo::define CLASS export ?METHOD ...?}
        summary {Makes methods of the class callable by each script.}
        description {
            Exports each METHOD of CLASS: a script can call it as `OBJECT METHOD`. It is the way to export a method whose name does not start with a lowercase letter. A METHOD that does not exist gives no error, and the export goes to a method of that name that a later `method` defines.
        }
        returns {An empty string.}
        see {{oo::define unexport} {oo::define method}}
        difference {Tcl 8.6 needs at least one METHOD.}
        argument METHOD {
            type {method name}
            optional
            repeats
            summary {A method to export.}
        }
        example {
            oo::class create Item {method Show {} {return item}}
            oo::define Item export Show
            [Item new] Show
        } item
        example {info class methods Item} Show
        error {
            oo::class create Item2 {method Hide {} {return h}}
            [Item2 new] Hide
        } {unknown method "Hide": must be destroy} {TCL LOOKUP METHOD Hide} -note {With no export, a method with a capital letter is private.}
    }

    subcommand unexport {
        synopsis {oo::define CLASS unexport ?METHOD ...?}
        summary {Makes methods of the class callable only with my.}
        description {
            Makes each METHOD of CLASS private: only `my` in a method of the object can call it. A METHOD that does not exist gives no error.
        }
        returns {An empty string.}
        see {{oo::define export} my}
        difference {Tcl 8.6 needs at least one METHOD.}
        argument METHOD {
            type {method name}
            optional
            repeats
            summary {A method to make private.}
        }
        example {
            oo::class create Acct {
                method total {} {my sum}
                method sum {} {return 42}
                unexport sum
            }
            [Acct new] total
        } 42
        example {info class methods Acct} total
        error {[Acct new] sum} {unknown method "sum": must be destroy or total} {TCL LOOKUP METHOD sum}
    }

    subcommand deletemethod {
        synopsis {oo::define CLASS deletemethod METHOD ?METHOD ...?}
        summary {Removes methods from the class.}
        description {
            Removes each METHOD from CLASS, also from the objects of the class that exist. A METHOD that the class does not define is an error, and the methods before it in the list are removed.
        }
        returns {An empty string.}
        see {{oo::define renamemethod} {oo::objdefine deletemethod}}
        argument METHOD {
            type {method name}
            repeats
            summary {A method of the class.}
        }
        example {
            oo::class create Box {method a {} {}; method b {} {}; method c {} {}}
            oo::define Box deletemethod a b
            info class methods Box
        } c
        error {oo::define Box deletemethod nope} {method nope does not exist} {TCL LOOKUP METHOD nope}
        error {oo::define Box deletemethod} {wrong # args: should be "deletemethod name ?name ...?"} {TCL WRONGARGS}
    }

    subcommand renamemethod {
        synopsis {oo::define CLASS renamemethod OLD NEW}
        summary {Gives a method of the class a new name.}
        description {
            Renames the method OLD of CLASS to NEW. The method keeps its arguments, its body, and its export state. NEW cannot be the name of a method of the class.
        }
        returns {An empty string.}
        see {{oo::define deletemethod} {oo::objdefine renamemethod}}
        argument OLD {
            type {method name}
            summary {The name of a method of the class.}
        }
        argument NEW {
            type {method name}
            summary {The new name.}
        }
        example {
            oo::class create Box {method get {} {return box}}
            oo::define Box renamemethod get fetch
            [Box new] fetch
        } box
        example {info class methods Box} fetch
        error {oo::define Box renamemethod nope x} {method nope does not exist} {TCL LOOKUP METHOD nope}
        error {oo::define Box renamemethod fetch fetch} {cannot rename method to itself} {TCL OO RENAME_TO_SELF}
        error {oo::define Box renamemethod fetch} {wrong # args: should be "oo::define Box renamemethod oldName newName"} {TCL WRONGARGS}
    }

    subcommand self {
        synopsis {oo::define CLASS self DEFINITION}
        synopsis {oo::define CLASS self WORD ?ARG ...?}
        synopsis {oo::define CLASS self}
        summary {Changes the definition of the class object itself, as oo::objdefine does.}
        description {
            Runs DEFINITION, or the definition word WORD with its ARG words, on the object CLASS in place of its instances, as `oo::objdefine CLASS` does. A method of `self` is a method of the class, such as a factory `CLASS make`, and the instances of the class do not have it.

            With no argument, it gives the full name of CLASS.
        }
        returns {An empty string, or the full name of CLASS with no argument.}
        see {oo::objdefine {oo::define method}}
        difference {In Tcl 8.6, `self` with no argument is an error of the count of arguments.}
        argument DEFINITION {
            type script
            optional
            summary {A script of the words of `oo::objdefine`.}
        }
        example {
            oo::class create Pt
            oo::define Pt self method origin {} {my new}
            string match ::oo::Obj* [Pt origin]
        } 1
        example {
            oo::define Pt self {method count {} {return 0}}
            Pt count
        } 0
        example {oo::define Pt self} ::Pt -tcl 9.1
        error {oo::define Pt self} {wrong # args: should be "self arg ?arg ...?"} {TCL WRONGARGS} -tcl 8.6
        error {[Pt new] count} {unknown method "count": must be destroy} {TCL LOOKUP METHOD count} -note {An instance does not have a method of the class object.}
        error {oo::define Pt self method} {wrong # args: should be "method name args body"} {TCL WRONGARGS} -tcl 8.6
        error {oo::define Pt self method} {wrong # args: should be "method name ?option? args body"} {TCL WRONGARGS} -tcl 9.1
    }
    subcommand private {
        synopsis {oo::define CLASS private DEFINITION}
        synopsis {oo::define CLASS private WORD ?ARG ...?}
        synopsis {oo::define CLASS private}
        summary {Makes private methods and variables of the class.}
        since 1.0.0-beta.19
        tcl 9.1
        description {
            Runs DEFINITION, or the definition word WORD with its ARG words, in a private context (TIP 500). There `method`, `forward`, and `variable` make private definitions. `method NAME -private ARGS BODY` makes one private method too.

            Only the methods of CLASS see a private method of CLASS: `my NAME`, `[self] NAME`, and a call on another instance of CLASS find it before the other methods of the name, and `next` in it goes on to them. Each other caller, a subclass too, sees no such method. `self call` gives the word `private` for it. `export` and `unexport` make a private method public or unexported.

            A private variable NAME of CLASS is the variable `ID : NAME` of the namespace of the object, where ID is `info object creationid CLASS`. The methods of CLASS see it as NAME, also with `my variable` and `my varname`, so a subclass can have its own variable of the same name. `info class variables CLASS -private` gives the private variables, and `info class methods CLASS -scope private` gives the private methods.

            With no argument, it gives 1 in a private context, else 0.
        }
        returns {The result of DEFINITION or WORD.}
        see {{oo::define method} {oo::define variable} {info class}}
        argument DEFINITION {
            type script
            optional
            summary {A script of the words of `oo::define`.}
        }
        example {
            oo::class create Acct {
                variable total
                constructor {} {set total 0}
                private method Add {n} {incr total $n}
                method deposit {n} {my Add $n}
            }
            set ac [Acct new]
            $ac deposit 5
        } 5
        example {info class methods Acct -scope private} Add
        error {$ac Add 1} {unknown method "Add": must be deposit or destroy} {TCL LOOKUP METHOD Add}
        example {
            oo::define Acct private variable secret
            info class variables Acct -private
        } secret
    }
    subcommand definitionnamespace {
        synopsis {oo::define CLASS definitionnamespace ?KIND? NAMESPACE}
        summary {Sets the namespace of the definition words of the instances of the class.}
        since 1.0.0-beta.19
        tcl 9.1
        description {
            Sets the definition namespace of KIND of CLASS (TIP 524). KIND is `-class`, the default, for `oo::define` of an instance that is a class, or `-instance` for `oo::objdefine` of an instance. A unique prefix of KIND is enough. The words of the definition then run in NAMESPACE, and the words of `::oo::define` are not there. NAMESPACE must exist, and an empty NAMESPACE removes the namespace of the kind. `info class definitionnamespace CLASS ?KIND?` gives it.
        }
        returns {An empty string.}
        argument KIND {
            type {`-class` or `-instance`}
            optional
            default {`-class`}
            summary {The command that uses the namespace.}
        }
        argument NAMESPACE {
            type {namespace name}
            summary {The namespace of the words, or an empty string.}
        }
        example {
            namespace eval ::words {proc hello {} {return hi}}
            oo::class create Meta {superclass oo::class}
            oo::define Meta definitionnamespace ::words
            Meta create Made
            oo::define Made hello
        } hi
        example {info class definitionnamespace Meta} ::words
        example {
            oo::class create Base
            oo::define Base definitionnamespace -instance ::words
            oo::objdefine [Base new] hello
        } hi
        error {oo::define Base definitionnamespace -x ::words} {bad kind "-x": must be -class or -instance} {TCL LOOKUP INDEX kind -x}
        error {oo::define Base definitionnamespace ::nowhere} {namespace "::nowhere" not found} {TCL LOOKUP NAMESPACE ::nowhere}
        error {oo::define oo::object definitionnamespace ::words} {may not modify the definition namespace of the root classes} {TCL OO MONKEY_BUSINESS}
    }

}
