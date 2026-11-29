# The command reference: next. The format is in
# docs/dev/reference-format.md.

command next {
    area objects
    since 1.0.0-beta.1
    synopsis {next ?ARG ...?}
    synopsis {nextto CLASS ?ARG ...?}
    summary {In a method, calls the next method of the same name in the chain, such as the one of the parent class.}
    description {
        Calls the next method of the chain of the running call with the ARG words, and gives its result. The chain of a call has each method of that name that the object can reach, in this order: the filters, the methods of the mixins, the method of the object, the method of its class, and the methods of the superclasses. `next` in a method of a subclass calls the method of its superclass, and `next` in a mixin calls the method that it wraps.

        `next` gives no word of its own call to the next method: pass the arguments again, such as `next {*}$args`. In a constructor, `next` runs the constructor of the superclass, and in a destructor the destructor of the superclass.

        `nextto CLASS ?ARG ...?` calls the method of CLASS in the chain, after the running method, and skips the ones between. CLASS must have a method in the chain after the running one.

        `next` and `nextto` work only in the code of a method, a constructor, a destructor, or a filter. At the end of the chain, `next` is an error: `self next` tells whether a next method exists. The examples of this page run in order in one interpreter.
    }
    returns {The result of the next method.}
    names {nextto oo::Helpers::next oo::Helpers::nextto}
    see {self my {oo::define superclass} {oo::define mixin} {oo::define filter}}
    difference {Outside a method, Tcl gives `invalid command name "next"` or `invalid command name "nextto"`.}
    difference {When the next method gets a wrong count of arguments, the usage of the error is the call of the method, such as `d speak x`. Tcl 8.6 gives the usage as a call of `next`: `next x`.}
    difference {For a CLASS of `nextto` that is not an object, Tcl 8.6 gives `NAME does not refer to an object`.}
    argument CLASS {
        type {class name}
        summary {For `nextto`, the class of the method to call.}
    }
    argument ARG {
        type string
        optional
        repeats
        summary {An argument of the next method.}
    }
    example {
        oo::class create Animal {method speak {x} {return "animal $x"}}
        oo::class create Dog {
            superclass Animal
            method speak {x} {return "dog, [next $x]"}
        }
        Dog create d
        d speak hi
    } {dog, animal hi}
    example {
        oo::class create Loud {method speak {x} {string toupper [next $x]}}
        oo::define Dog mixin Loud
        d speak hi
    } {DOG, ANIMAL HI}
    example {
        oo::define Dog method speak {x} {return "dog, [nextto Animal $x!]"}
        d speak hi
    } {DOG, ANIMAL HI!} -note {nextto calls the method of one class of the chain.}
    example {
        oo::class create Pt {
            variable x
            constructor {v} {set x $v}
        }
        oo::class create Pt3 {
            superclass Pt
            variable z
            constructor {v w} {next $v; set z $w}
            method sum {} {my variable x; expr {$x + $z}}
        }
        [Pt3 new 1 2] sum
    } 3
    error {next} {next may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    error {nextto Animal} {nextto may only be called from inside a method} {TCL OO CONTEXT_REQUIRED}
    error {
        oo::define Animal method speak {x} {next $x}
        d speak hi
    } {no next method implementation} {TCL OO NOTHING_NEXT}
    error {
        oo::define Dog method speak {x} {nextto Dog}
        d speak hi
    } {method implementation by "Dog" not reachable from here} {TCL OO CLASS_NOT_REACHABLE}
    error {
        oo::class create Other
        oo::define Dog method speak {x} {nextto Other}
        d speak hi
    } {method has no non-filter implementation by "Other"} {TCL OO CLASS_NOT_THERE}
    error {
        oo::define Dog method speak {x} {nextto nope}
        d speak hi
    } {class "nope" does not exist} {TCL LOOKUP CLASS nope}
    error {
        oo::define Dog method speak {x} {nextto}
        d speak hi
    } {wrong # args: should be "nextto class ?arg...?"} {TCL WRONGARGS}
    error {
        oo::define Dog method speak {x} {next}
        oo::define Animal method speak {x} {return $x}
        d speak hi
    } {wrong # args: should be "d speak x"} {TCL WRONGARGS} -note {next gives the next method no argument of its own call.}
}
