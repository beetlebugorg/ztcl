# The command reference: rename. The format is in
# docs/dev/reference-format.md.

command rename {
    area procs
    since 1.0.0-beta.1
    synopsis {rename OLDNAME NEWNAME}
    summary {Gives a command a new name, or removes it.}
    description {
        Gives the command OLDNAME the name NEWNAME. The old name stops working. Each kind of command can get a new name: a proc, a built-in command such as `set`, an ensemble, and a coroutine.

        An empty NEWNAME removes the command. A NEWNAME that is the name of a command is an error. A name with `::` is in that namespace, and a name with no `::` is in the current namespace.

        The common use is a wrapper: rename a command, and make a proc of the old name that calls it.
    }
    returns {An empty string.}
    see {proc {info commands} {namespace origin} {trace add}}
    difference {A proc that goes to another namespace keeps running in its first namespace. In Tcl 8.6 its body runs in the new namespace.}
    argument OLDNAME {
        type {command name}
        summary {The name of the command.}
    }
    argument NEWNAME {
        type {command name}
        summary {The new name, or an empty string to remove the command.}
    }
    example {
        proc a {} {return 1}
        rename a b
        b
    } 1
    example {
        rename b {}
        info commands b
    } {} -note {An empty NEWNAME removes the command.}
    example {
        rename set myset
        myset q 5
        rename myset set
        set q
    } 5
    example {
        proc inc {name} {upvar 1 $name v; incr v}
        rename inc _inc
        proc inc {name} {_inc $name; _inc $name}
        set n 0
        inc n
    } 2 -note {A wrapper calls the old command by its new name.}
    error {rename a} {wrong # args: should be "rename oldName newName"} {TCL WRONGARGS}
    error {rename nosuch b} {can't rename "nosuch": command doesn't exist} NONE
    error {rename nosuch {}} {can't delete "nosuch": command doesn't exist} NONE
    error {proc ra {} {}; proc rb {} {}; rename ra rb} {can't rename to "rb": command already exists} NONE
}
