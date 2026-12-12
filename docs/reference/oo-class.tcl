# The command reference: oo::class. The format is in
# docs/dev/reference-format.md.

command oo::class {
    area objects
    since 1.0.0-beta.1
    synopsis {oo::class create NAME ?DEFINITION?}
    synopsis {oo::class new ?DEFINITION?}
    summary {Makes a class of TclOO, the object system of Tcl.}
    description {
        Makes a class. A class is an object that makes other objects, its instances. Each instance is a command: the first word after its name is the name of a method, and the other words are the arguments of that method.

        DEFINITION is a script of the words of `oo::define`: `constructor`, `destructor`, `method`, `variable`, `superclass`, `mixin`, `filter`, `forward`, `export`, `unexport`, `deletemethod`, `renamemethod`, and `self`. `oo::define` can change the class later, and a change goes to each instance at once.

        A class has the methods `create`, `new`, and `destroy`. `CLASS create NAME ?ARG ...?` makes an instance with the command NAME, and `CLASS new ?ARG ...?` makes one with a name such as `::oo::Obj12`. The ARG words go to the constructor. `OBJECT destroy` runs the destructor and removes the object, its command, and its namespace. A rename of the command of an object to the empty string also destroys it.

        A method whose name starts with a lowercase letter is exported: a script can call it as `OBJECT NAME`. Each other method is private to the object, and only `my` calls it. A call of a method that does not exist, or that is not exported, gives an error that lists the exported methods.

        `oo::object` is the root class: each class has it as a superclass. `oo::object create NAME` makes a plain object with only the method `destroy`, for use with `oo::objdefine`. `oo::class` is the class of each class, so `oo::class create` is a call of its method `create`.

        In the 9.1 mode, two more classes exist. A class made with `oo::abstract create NAME` has no exported method `create` and `new`, so only its subclasses have instances. A class made with `oo::singleton` has one instance: `new` gives the same object each time, and `destroy` and `clone` of the instance are errors. In a method, `callback METHOD ?ARG ...?` gives a command prefix that calls `my METHOD`, and `mymethod` is the same word. `classvariable NAME ...` links variables of the namespace of the class to the method. `link ?SPEC ...?` makes a command in the namespace of the method for each SPEC, `CMD` or `{CMD METHOD}`, that calls `my METHOD`.

        TclOO is in each build, with no capability and no `package require`. The examples of this page run in order in one interpreter.
    }
    returns {The full name of the new class, such as `::Note`.}
    names {oo::object oo::abstract oo::singleton oo::Helpers::callback oo::Helpers::mymethod oo::Helpers::classvariable oo::Helpers::link}
    difference {Tcl 8.6 has no method `new` of `oo::class` itself, so `oo::class new` is an error there, and the error of an unknown method of `oo::class` lists only `create` and `destroy`.}
    see {oo::define oo::objdefine oo::copy my self next}
    difference {Tcl 9.1 has more definition words and classes of TclOO, such as `private`, `classmethod`, `initialise`, `oo::abstract`, and `oo::singleton`. The 9.1 mode of ztcl, the default, has `classmethod`, `initialise`, `oo::abstract`, and `oo::singleton`. The 8.6 mode has the words and classes of Tcl 8.6 only, with none of these. Neither mode has `private`.}
    example {
        oo::class create Note {
            variable text
            constructor {t} {set text $t}
            method show {} {return "note: $text"}
        }
    } ::Note
    example {
        Note create milk "buy milk"
        milk show
    } {note: buy milk}
    example {info object class milk} ::Note
    example {
        milk destroy
        info object isa object milk
    } 0
    example {
        oo::object create plain
        info object class plain
    } ::oo::object
    error {
        Note create bread "buy bread"
        bread nope
    } {unknown method "nope": must be destroy or show} {TCL LOOKUP METHOD nope}
    error {oo::class create} {wrong # args: should be "oo::class create objectName ?arg ...?"} {TCL WRONGARGS}
    error {oo::class bogus} {unknown method "bogus": must be create, destroy or new} {TCL LOOKUP METHOD bogus}
    error {Note} {wrong # args: should be "Note method ?arg ...?"} {TCL WRONGARGS}

    subcommand create {
        synopsis {oo::class create NAME ?DEFINITION?}
        synopsis {CLASS create NAME ?ARG ...?}
        summary {Makes a class, or an instance of a class, with a given name.}
        description {
            `oo::class create NAME ?DEFINITION?` makes the class NAME and runs DEFINITION in it, as `oo::define NAME DEFINITION` does. An error of DEFINITION removes the new class, and `create` gives that error.

            `CLASS create NAME ?ARG ...?` makes an instance of CLASS with the command NAME, and runs the constructor of the class with the ARG words. A NAME with no `::` goes in the current namespace. When the constructor gives an error, the new object is removed and `create` gives that error.

            A NAME that is the name of a command that exists is an error.
        }
        returns {The full name of the new class or object.}
        see {{oo::class new} oo::define}
        argument NAME {
            type {command name}
            summary {The name of the new class or object.}
        }
        argument DEFINITION {
            type script
            optional
            summary {The words of `oo::define` for the new class.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {An argument of the constructor.}
        }
        example {
            oo::class create Pt {
                variable x
                constructor {v} {set x $v}
                method x {} {set x}
            }
        } ::Pt
        example {
            Pt create p 3
            p x
        } 3
        example {
            namespace eval geo {}
            Pt create geo::q 4
        } ::geo::q
        example {
            oo::class create Bad {constructor {} {error "no points"}}
            catch {Bad create b}
            info commands b
        } {} -note {An error of the constructor removes the new object.}
        example {
            catch {oo::class create Half {method a {} {}; error stop}}
            info commands Half
        } {} -note {An error of the definition removes the new class.}
        error {Pt create p 5} {can't create object "p": command already exists with that name} {TCL OO OVERWRITE_OBJECT}
        error {Pt create r} {wrong # args: should be "Pt create r v"} {TCL WRONGARGS}
        error {oo::class create Bad2 {method}} {wrong # args: should be "method name args body"} {TCL WRONGARGS} -tcl 8.6
        error {oo::class create Bad2 {method}} {wrong # args: should be "method name ?option? args body"} {TCL WRONGARGS} -tcl 9.1
    }

    subcommand new {
        synopsis {oo::class new ?DEFINITION?}
        synopsis {CLASS new ?ARG ...?}
        summary {Makes a class, or an instance of a class, with a new unique name.}
        description {
            Makes a class or an instance, as `create` does, with a name that the interpreter picks, such as `::oo::Obj12`. Keep the result in a variable to call the object.

            `CLASS new ?ARG ...?` gives each ARG word to the constructor.
        }
        returns {The full name of the new class or object.}
        see {{oo::class create}}
        argument DEFINITION {
            type script
            optional
            summary {The words of `oo::define` for the new class.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {An argument of the constructor.}
        }
        example {string match ::oo::Obj* [oo::class new]} 1
        example {
            oo::class create Pt {
                variable x
                constructor {v} {set x $v}
                method x {} {set x}
            }
            set p [Pt new 5]
            $p x
        } 5
        example {
            set cls [oo::class new {method hi {} {return hi}}]
            [$cls new] hi
        } hi
        error {Pt new} {wrong # args: should be "Pt new v"} {TCL WRONGARGS}
        error {oo::class new {bogus}} {invalid command name "bogus"} {TCL LOOKUP COMMAND bogus}
    }
}
