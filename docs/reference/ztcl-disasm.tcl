# The command reference: ztcl::disasm. The format is in
# docs/dev/reference-format.md.

command ztcl::disasm {
    area ztcl
    since 1.0.0-beta.1
    setup {
        package require ztcl::disasm
        proc twice {x} {expr {$x * 2}}
    }
    synopsis {ztcl::disasm proc|script|lambda ARG}
    synopsis {ztcl::disasm machine proc|script|lambda ARG}
    synopsis {ztcl::disasm raw proc|script|lambda ARG}
    synopsis {ztcl::disasm verify RAW}
    summary {Shows the bytecode of a proc, a lambda, or a script.}
    description {
        Gives the listing of the bytecode of a proc, a lambda, or a script: a head line with the counts, then each instruction under the source line of its command. It reads only: it changes no proc and runs no code of the target.

        Load the module with `package require ztcl::disasm`. It needs no capability. The form of the listing is the form of this release, and it can change in each release.
    }
    returns {The listing as text.}
    page modules/disasm/
    example {lindex [split [ztcl::disasm proc twice] \n] 0} {twice: instructions 5, literals 1, slots 1, stack 2, jit after more calls}
    error {ztcl::disasm proc nosuch} {"nosuch" isn't a procedure} NONE
    error {ztcl::disasm bogus x} {bad type "bogus": must be lambda, proc, or script (ztcl::disasm)} NONE
    error {ztcl::disasm} {wrong # args: should be "ztcl::disasm ?machine|raw? proc|script|lambda arg"} {TCL WRONGARGS}

    subcommand machine {
        synopsis {ztcl::disasm machine proc|script|lambda ARG}
        summary {Shows the machine code of the JIT for each range of the bytecode.}
        description {
            Compiles the target with tier 1 of the JIT and gives the machine code under each instruction of the bytecode, then the tier 2 code of each loop that tier 2 can compile. A build with no JIT, such as WebAssembly, gives an error.
        }
        returns {The listing of the machine code as text.}
        example {string match {twice: tier 1, *} [lindex [split [ztcl::disasm machine proc twice] \n] 0]} 1
        error {ztcl::disasm machine proc nosuch} {"nosuch" isn't a procedure} NONE
    }

    subcommand raw {
        since 1.0.0-beta.26
        synopsis {ztcl::disasm raw proc|script|lambda ARG}
        summary {Gives each field of the bytecode as a dict, for the tools of the spec of the bytecode.}
        description {
            The keys are `ins`, `lits`, `sites`, `words`, `nodes`, `tables`, `ranges`, `names`, `params`, `max_stack`, `named`, and `hints`. Each item of `ins` is a list `{op x a b c}`. The page of the module gives the form of each key. `ztcl::disasm verify` takes the dict, also a changed one.
        }
        returns {A dict with the fields of the bytecode.}
        example {dict get [ztcl::disasm raw proc twice] ins} {{guard 0 3 0 0} {bin_vi 1 0 0 0} {ret 0 0 0 0} {eval_cmd 1 0 0 0} {jump 0 2 0 0}}
        example {dict keys [ztcl::disasm raw script {set a 1}]} {ins lits sites words nodes tables ranges names params max_stack named hints}
        error {ztcl::disasm raw bogus x} {bad type "bogus": must be lambda, proc, or script (ztcl::disasm raw)} NONE
        error {ztcl::disasm raw} {wrong # args: should be "ztcl::disasm ?machine|raw? proc|script|lambda arg"} {TCL WRONGARGS}
    }

    subcommand verify {
        since 1.0.0-beta.26
        synopsis {ztcl::disasm verify RAW}
        summary {Runs the verifier of the JIT on bytecode that it makes from a raw form.}
        description {
            RAW is a dict of `ztcl::disasm raw`, perhaps changed. An opcode can be a number, also one that is no instruction. The bytecode never runs. The result is `ok` and the stack depth before each instruction, with -1 where no path goes, or `fail`.
        }
        returns {`ok` and a list of depths, or `fail`.}
        example {ztcl::disasm verify [ztcl::disasm raw proc twice]} {ok {0 0 1 0 1}}
        example {ztcl::disasm verify [dict replace [ztcl::disasm raw proc twice] ins {{250 0 0 0 0}}]} fail
        error {ztcl::disasm verify {a b c}} {raw form: odd count of words} NONE
        error {ztcl::disasm verify} {wrong # args: should be "ztcl::disasm verify raw"} {TCL WRONGARGS}
    }
}
