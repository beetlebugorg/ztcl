# The command reference: catch. The format is in
# docs/dev/reference-format.md.

command catch {
    area errors
    since 1.0.0-beta.1
    synopsis {catch SCRIPT ?RESULTVAR? ?OPTIONSVAR?}
    summary {Runs a script and gives its return code in place of an error.}
    description {
        Runs SCRIPT in the current scope and gives its return code, so an error of SCRIPT does not stop the caller. The codes are 0 for a normal result, 1 for an error, 2 for `return`, 3 for `break`, and 4 for `continue`. A `return -level 0 -code N` with another integer gives N.

        RESULTVAR gets the result of SCRIPT, or the message of its error. OPTIONSVAR gets the options dict of the result. It always has `-code` and `-level`, and for an error also `-errorcode`, `-errorinfo`, `-errorline`, and `-errorstack`. `return -options` gives the same result again from a proc.

        The error `compute limit reached` of the [compute limit](limits/#the-compute-limit) goes through `catch`: SCRIPT stops, and the script with the `catch` stops too. `try` handles each code with a handler of its own.
    }
    returns {The return code of SCRIPT: an integer, 0 to 4 for the codes of Tcl.}
    see {try error throw return}
    difference {The error of the compute limit goes through `catch`, so a script cannot go on after the limit.}
    argument SCRIPT {
        type script
        summary {The script to run.}
    }
    argument RESULTVAR {
        type {variable name}
        optional
        summary {The variable for the result or the message of the error.}
    }
    argument OPTIONSVAR {
        type {variable name}
        optional
        summary {The variable for the options dict of the result.}
    }
    example {catch {expr {1 / 0}} msg} 1
    example {catch {expr {1 / 0}} msg; set msg} {divide by zero}
    example {catch {expr {1 / 0}} msg opts; dict get $opts -errorcode} {ARITH DIVZERO {divide by zero}}
    example {catch {set x 1} msg} 0
    example {catch {set x 1} msg opts; set opts} {-code 0 -level 0}
    example {list [catch {return 5}] [catch break] [catch continue]} {2 3 4}
    example {catch {return -level 0 -code 7 x}} 7
    example {
        catch {error x} msg opts
        lsort [dict keys $opts]
    } {-code -errorcode -errorinfo -errorline -errorstack -level}
    example "catch {set a 1\nerror b} msg opts; dict get \$opts -errorline" 2 -note {The error is on the second line of the script.}
    error {catch} {wrong # args: should be "catch script ?resultVarName? ?optionVarName?"} {TCL WRONGARGS}
    error {catch {} a b c} {wrong # args: should be "catch script ?resultVarName? ?optionVarName?"} {TCL WRONGARGS}
    error {catch {error x} ::nons::m} {can't set "::nons::m": parent namespace doesn't exist} {TCL LOOKUP VARNAME ::nons::m} -note {The error of the variable is an error of catch itself.}
}
