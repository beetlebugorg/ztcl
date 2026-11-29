# The command reference: my. The format is in
# docs/dev/reference-format.md.

command my {
    area objects
    since 1.0.0-beta.1
    synopsis {my METHOD ?ARG ...?}
    summary {In a method, calls a method of the same object, also one that is not exported.}
    description {
        Calls the method METHOD of the object of the running method with the ARG words, and gives its result. `my` calls each method of the object, also a private one: a method whose name does not start with a lowercase letter, or one of `unexport`.

        `my` is a command of the namespace of each object, so it exists only in the code of a method, a constructor, a destructor, or a script that runs in that namespace. Its full name, such as `::oo::Obj12::my`, calls the method from outside, for a callback.

        Each object has the private methods of `oo::object`, which `my` calls:

        - `my variable NAME ?NAME ...?` links each variable of the object to a local variable of the method, as `variable` does in a namespace.
        - `my varname NAME` gives the full name of a variable of the object, for `vwait` or `trace`.
        - `my eval SCRIPT` runs SCRIPT in the namespace of the object.
        - `my unknown NAME ?ARG ...?` runs for a call of a method that does not exist. A class that defines `unknown` gets these calls.
        - `my <cloned> SOURCE` runs in a copy of `oo::copy`.

        The call goes through the whole chain of the method: a filter, a mixin, and a method of the object come before the method of the class, as for a call from outside.
    }
    returns {The result of the method.}
    see {self next {oo::define method} {oo::define unexport}}
    argument METHOD {
        type {method name}
        summary {A method of the object.}
    }
    argument ARG {
        type string
        optional
        repeats
        summary {An argument of the method.}
    }
    example {
        oo::class create Acct {
            method total {} {expr {[my Sum] * 2}}
            method Sum {} {return 21}
        }
        Acct create a
        a total
    } 42
    example {
        oo::class create Box {
            method put {v} {my variable item; set item $v}
            method get {} {my variable item; set item}
        }
        Box create b
        b put milk
        b get
    } milk
    example {
        oo::define Box method name {} {my varname item}
        string match ::oo::Obj*::item [b name]
    } 1
    example {
        oo::define Box method peek {} {my eval {set item}}
        b peek
    } milk
    example {
        oo::define Box method unknown {name args} {return "no method $name"}
        oo::define Box method try {} {my zz}
        b try
    } {no method zz}
    error {my foo} {invalid command name "my"} {TCL LOOKUP COMMAND my} -note {my exists only in the code of a method.}
    error {
        oo::define Acct method bad {} {my nope}
        a bad
    } {unknown method "nope": must be <cloned>, Sum, bad, destroy, eval, total, unknown, variable or varname} {TCL LOOKUP METHOD nope}
    error {
        oo::define Acct method bad2 {} {my}
        a bad2
    } {wrong # args: should be "my method ?arg ...?"} {TCL WRONGARGS}
}
