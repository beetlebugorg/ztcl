# The command reference: unknown. The format is in
# docs/dev/reference-format.md.

command unknown {
    area procs
    since 1.0.0-beta.1
    synopsis {unknown COMMANDNAME ?ARG ...?}
    summary {Runs for a command name that does not exist.}
    description {
        When a script calls a command that does not exist, ztcl calls `unknown` with the name and each argument of that call. The result of `unknown` is the result of the call.

        The built-in `unknown` gives the error `invalid command name "NAME"`. A proc of the name `unknown` replaces it, and can load the command, make it, or call another one. With no `unknown` command, the error is the same.

        `namespace unknown` sets a handler for one namespace in place of `unknown`.
    }
    returns {The result of the handler, for the call of the missing command.}
    see {{namespace unknown} proc rename}
    argument COMMANDNAME {
        type string
        summary {The name of the command that does not exist.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of the call.}
    }
    example {
        rename unknown builtin_unknown
        proc unknown {args} {return "made: $args"}
        nosuch 1 2
    } {made: nosuch 1 2} -note {The first line keeps the built-in unknown under another name.}
    example {
        proc unknown {name args} {
            if {$name eq "hello"} {proc hello {} {return hi}; return [hello]}
            error "no $name"
        }
        hello
    } hi -note {The handler makes the command and calls it. The next call of hello needs no handler.}
    example {
        rename unknown {}
        catch {zzz} m
        rename builtin_unknown unknown
        set m
    } {invalid command name "zzz"} -note {With no unknown command the error is the same. The last rename puts the built-in unknown back.}
    error {nosuchcommand} {invalid command name "nosuchcommand"} {TCL LOOKUP COMMAND nosuchcommand}
    error {unknown} {wrong # args: should be "unknown commandName ?arg ...?"} {TCL WRONGARGS}
    error {unknown foo bar} {invalid command name "foo"} {TCL LOOKUP COMMAND foo}
}
