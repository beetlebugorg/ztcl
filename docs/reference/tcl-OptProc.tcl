# The command reference: tcl::OptProc. The format is in
# docs/dev/reference-format.md.

command tcl::OptProc {
    area system
    since 1.0.0-beta.1
    capability package
    flags {--allow package}
    setup {package require opt}
    synopsis {tcl::OptProc NAME DESCRIPTION BODY}
    summary {Makes a proc whose arguments are checked against a description of flags and parameters.}
    description {
        The opt package 0.4.9 (0.4.10 in Tcl 9.x) of the Tcl library, with `package require opt`. `tcl::OptProc` makes the proc NAME, which parses its words with DESCRIPTION before BODY runs. BODY sees a variable for each item of DESCRIPTION, and the variable `Args` with the words of the call.

        DESCRIPTION is a list of items. Each item is a list of a name, a type, a default value, and a help text:

        - `{-loud}`: a flag of the type `boolflag`. Its variable is 1 when the call has the flag, and 0 otherwise.
        - `{-size -int 10 "help"}`: a flag with a value of a type. The word after the flag is the value.
        - `{name -string "help"}`: a parameter that the call must give.
        - `{?name? -int 7 "help"}`: an optional parameter with its default. A word that does not fit its type stays for the next item.
        - `{args -list {} "help"}`: the rest of the words.

        The types are `-int`, `-float`, `-boolean`, `-string`, `-list`, `-choice LIST`, and `-any`. With no type, the type comes from the default value, such as `-int` for `7`. A `-string` value cannot start with `-`. A `-float` value becomes a floating-point number, and a `-boolean` value becomes 1 or 0.

        A flag of a call can be a unique prefix of its name, in any case: `-l` is `-loud`. `--` ends the flags. `-help` gives an error with a table of the items, and a missing, bad, or extra word gives an error with that table. Each error of a parse has the `-errorcode` `NONE`.

        The package also has the helpers of lists and variables of the Tcl library: `tcl::Lempty`, `tcl::Lget`, `tcl::Lvarset`, `tcl::Lvarset1`, `tcl::Lvarincr`, `tcl::Lvarpop`, `tcl::Lassign`, `tcl::SetMax`, and `tcl::SetMin`, and `tcl::OptCheckType`. The package needs the capability `package`.
    }
    returns {An empty string.}
    see {proc tcl::prefix}
    names {tcl::OptKeyRegister tcl::OptKeyDelete tcl::OptKeyParse tcl::OptKeyError tcl::OptParse tcl::OptProcArgGiven tcl::OptCheckType tcl::Lempty tcl::Lget tcl::Lvarset tcl::Lvarset1 tcl::Lvarincr tcl::Lvarpop tcl::Lassign tcl::SetMax tcl::SetMin}
    argument NAME {
        type {proc name}
        summary {The name of the new proc.}
    }
    argument DESCRIPTION {
        type list
        summary {The list of the flags and the parameters of the proc.}
    }
    argument BODY {
        type script
        summary {The body of the proc.}
    }
    example {package require opt} 0.4.9 -tcl 8.6
    example {package require opt} 0.4.10 -tcl 9.1
    example {
        tcl::OptProc greet {{name -string "who"} {-loud}} {list $name $loud}
        list [greet Ann -l] [greet Ann]
    } {{Ann 1} {Ann 0}}
    example {
        tcl::OptProc area {{w -int 1 "width"} {?h? -int 2 "height"} {-unit -choice {cm in} "unit"}} {list [expr {$w * $h}] $unit}
        list [area 3] [area 3 4 -unit in]
    } {{6 cm} {12 in}} -note {The default of a -choice flag is its first choice.}
    example {
        tcl::OptProc f {{-v -float 1.5 "v"} {-b -boolean 0 "b"}} {list $v $b}
        list [f] [f -V 2 -b yes]
    } {{1.5 0} {2.0 1}}
    example {
        set l {a b c}
        list [tcl::Lvarpop l] $l [tcl::Lempty $l]
    } {a {b c} 0}
    error {
        tcl::OptProc greet {{name -string "who"} {-loud}} {}
        greet
    } {no value given for parameter "name" (use -help for full usage) :
    name string () who} NONE
    error {
        tcl::OptProc greet {{name -string "who"} {-loud}} {}
        greet Ann -x
    } {too many arguments (unexpected argument(s): -x), usage:
    Var/FlagName Type     Value   Help
    ------------ ----     -----   ----
    (-help                        gives this help)
    name         string   ()      who
    -loud        boolflag (false)} NONE
    error {
        tcl::OptProc greet {{name -string "who"} {-loud}} {}
        greet -help
    } {Usage information:
    Var/FlagName Type     Value   Help
    ------------ ----     -----   ----
    (-help                        gives this help)
    name         string   ()      who
    -loud        boolflag (false)} NONE
    error {
        tcl::OptProc area {{w -int 1 "width"}} {}
        area x
    } {bad value "x" for parameter
    w int (1) width} NONE
    error {tcl::OptProc} {wrong # args: should be "tcl::OptProc name desc body"} {TCL WRONGARGS}

    subcommand OptKeyRegister {
        synopsis {tcl::OptKeyRegister DESCRIPTION ?KEY?}
        summary {Keeps a description of arguments under a key, for tcl::OptKeyParse.}
        description {Keeps DESCRIPTION, in the form of `tcl::OptProc`, under KEY, and gives KEY. With no KEY, the key is the next free integer from 0. A second description with the same KEY replaces the first.}
        returns {The key.}
        see {{tcl::OptProc OptKeyParse} {tcl::OptProc OptKeyDelete}}
        argument DESCRIPTION {
            type list
            summary {The list of the flags and the parameters.}
        }
        argument KEY {
            type string
            optional
            summary {The name of the description.}
        }
        example {tcl::OptKeyRegister {{x -int 0 "x"} {-y}} k1} k1
        example {tcl::OptKeyRegister {{-z}}} 0
        error {tcl::OptKeyRegister} {wrong # args: should be "tcl::OptKeyRegister desc ?key?"} {TCL WRONGARGS}
    }

    subcommand OptKeyParse {
        synopsis {tcl::OptKeyParse KEY ARGLIST}
        summary {Parses a list of words with a kept description, and sets a variable for each item.}
        description {Parses ARGLIST with the description of KEY, and sets a variable for each item in the frame of the caller, as the body of a proc of `tcl::OptProc` sees them. A word that does not fit is an error with the table of the items.}
        returns {An empty string.}
        see {{tcl::OptProc OptKeyRegister} {tcl::OptProc OptParse}}
        argument KEY {
            type string
            summary {A key of `tcl::OptKeyRegister`.}
        }
        argument ARGLIST {
            type list
            summary {The words to parse.}
        }
        example {
            tcl::OptKeyRegister {{x -int 0 "x"} {-y}} k1
            proc g {args} {tcl::OptKeyParse k1 $args; list $x $y}
            list [g 5 -y] [g 5]
        } {{5 1} {5 0}}
        error {tcl::OptKeyParse nokey {}} {can't read "OptDesc(nokey)": no such element in array} {TCL READ VARNAME}
        error {tcl::OptKeyParse k} {wrong # args: should be "tcl::OptKeyParse key arglist"} {TCL WRONGARGS}
    }

    subcommand OptParse {
        synopsis {tcl::OptParse DESCRIPTION ARGLIST}
        summary {Parses a list of words with a description, and sets a variable for each item.}
        description {Parses ARGLIST with DESCRIPTION once, with no key to keep, and sets a variable for each item in the frame of the caller.}
        returns {An empty string.}
        see {{tcl::OptProc OptKeyParse}}
        argument DESCRIPTION {
            type list
            summary {The list of the flags and the parameters.}
        }
        argument ARGLIST {
            type list
            summary {The words to parse.}
        }
        example {
            tcl::OptParse {{x -int 0 "x"} {-v}} {7 -v}
            list $x $v
        } {7 1}
        error {tcl::OptParse {{x -int 0 "x"}} {a}} {bad value "a" for parameter
    x int (0) x} NONE
        error {tcl::OptParse {}} {wrong # args: should be "tcl::OptParse desc arglist"} {TCL WRONGARGS}
    }

    subcommand OptKeyDelete {
        synopsis {tcl::OptKeyDelete KEY}
        summary {Removes a kept description.}
        description {Removes the description of KEY. A later parse with KEY is an error.}
        returns {An empty string.}
        see {{tcl::OptProc OptKeyRegister}}
        argument KEY {
            type string
            summary {A key of `tcl::OptKeyRegister`.}
        }
        example {
            tcl::OptKeyRegister {{-z}} k2
            tcl::OptKeyDelete k2
        } {}
        error {tcl::OptKeyDelete nokey} {can't unset "OptDesc(nokey)": no such element in array} {TCL LOOKUP ELEMENT nokey}
        error {tcl::OptKeyDelete} {wrong # args: should be "tcl::OptKeyDelete key"} {TCL WRONGARGS}
    }

    subcommand OptKeyError {
        synopsis {tcl::OptKeyError PREFIX KEY}
        summary {Gives an error with a text and the table of the items of a description.}
        description {Gives an error whose message is PREFIX, a newline, and the table of the items of the description of KEY, as a bad call of a proc of `tcl::OptProc` gives it.}
        returns {No result: the command always gives an error.}
        see {{tcl::OptProc OptKeyRegister}}
        argument PREFIX {
            type string
            summary {The first line of the message.}
        }
        argument KEY {
            type string
            summary {A key of `tcl::OptKeyRegister`.}
        }
        example {
            tcl::OptKeyRegister {{x -int 0 "x"}} k3
            catch {tcl::OptKeyError "bad call:" k3} m
            lindex [split $m \n] 0
        } {bad call:}
        error {
            tcl::OptKeyRegister {{x -int 0 "x"}} k3
            tcl::OptKeyError "bad call:" k3
        } {bad call:
    Var/FlagName Type Value Help
    ------------ ---- ----- ----
    (-help                  gives this help)
    x            int  (0)   x} NONE
    }

    subcommand OptProcArgGiven {
        synopsis {tcl::OptProcArgGiven NAME}
        summary {In a proc of tcl::OptProc, tells whether the call gave a flag or a parameter.}
        description {Gives 1 when the last call of the proc that runs it had the item NAME, such as `-q`, and 0 when the item has its default. NAME has no regard to case.}
        returns {1 or 0.}
        see {{tcl::OptProc}}
        argument NAME {
            type string
            summary {The name of an item, such as `-q`.}
        }
        example {
            tcl::OptProc h {{-q}} {tcl::OptProcArgGiven -q}
            list [h] [h -q]
        } {0 1}
        error {tcl::OptProcArgGiven -q} {bad level "0"} {TCL LOOKUP STACK_LEVEL 0} -note {Outside a proc, the command has no call to read.}
        error {tcl::OptProcArgGiven} {wrong # args: should be "tcl::OptProcArgGiven argname"} {TCL WRONGARGS}
    }
}
