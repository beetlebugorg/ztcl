# The command reference: safe::interpCreate. The format is in
# docs/dev/reference-format.md.

command safe::interpCreate {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package,interp,file,channels}
    synopsis {safe::interpCreate ?CHILD? ?-accessPath LIST? ?-statics BOOL? ?-noStatics? ?-nested BOOL? ?-nestedLoadOk? ?-deleteHook SCRIPT?}
    summary {Makes a safe child interpreter that can source files only from the folders of an access path.}
    description {
        The safe package 0.10 of the Tcl library (the Safe Base). It makes a safe child with aliases into the parent for `source`, `load`, `glob`, `encoding`, `exit`, `info nameofexecutable`, and the `file` subcommands that read no file, and for `clock` when the parent has the capability `clock`. The package loads at the first call of one of its commands, and `package require safe` gives 0.10.

        The child sees each folder of its access path only as a token, such as `$p(:0:)`, and its `auto_path` and `tcl_library` are tokens. An alias turns the tokens back into the folders and checks each path against the access path, so `source` reads only a file in a folder of the access path. A path outside it gives the error `permission denied`, and the log command of `safe::setLogCmd` gets the reason.

        The commands of the package:

        - `safe::interpCreate` makes a new safe child and sets it up.
        - `safe::interpInit` sets up a child that exists.
        - `safe::interpConfigure` reads or changes the options of a child.
        - `safe::interpAddToAccessPath` and `safe::interpFindInAccessPath` give the token of a folder.
        - `safe::interpDelete` runs the delete hook and deletes the child.
        - `safe::setLogCmd` sets the command for the messages of each check.

        CHILD comes first, before the options. With no CHILD the name is `interpN`, as for `interp create`. With no `-accessPath`, the access path is the `auto_path` of the parent. The options are read with the parser of `tcl::OptProc`: a bad option gives an error with a table of the options.

        The commands need the capabilities `package` and `interp`, and the alias of `source` needs `file` and `channels` in the parent. `exit` in the child deletes the child, and `exit` with a code is an error of the count of arguments.
    }
    returns {The name of the new child.}
    names {safe::interpInit safe::interpConfigure safe::interpDelete safe::interpAddToAccessPath safe::interpFindInAccessPath safe::setLogCmd}
    see {{interp create} {interp alias} source tcl::OptProc}
    difference {A safe child of ztcl has a hidden `source` only when its parent has the capability `channels`, so the source alias reads the file in the parent and evaluates its text in the child. The child has the small `package` command, which loads the built-in modules and runs no `ifneeded` script.}
    argument CHILD {
        type {interpreter path}
        optional
        summary {The name of the new child.}
    }
    option -accessPath {
        value LIST
        type {list of folders}
        default {the auto_path of the parent}
        summary {Gives the folders that the child can read files from.}
        description {The child gets a token for each folder, in order: `$p(:0:)` for the first one. In Tcl 8.6 its `auto_path` is the list of the tokens. In Tcl 9.1 its `auto_path` comes from `-autoPath`, and is empty with no `-autoPath`.}
        example {set c [safe::interpCreate -accessPath {/a /b}]; interp eval $c {set auto_path}} {{$p(:0:)} {$p(:1:)}} -tcl 8.6
        example {set c [safe::interpCreate -accessPath {/a /b}]; interp eval $c {set auto_path}} {} -tcl 9.1 -note {The `auto_path` of the child comes from `-autoPath`.}
        example {set auto_path {/lib1}; safe::interpConfigure [safe::interpCreate] -accessPath} {-accessPath /lib1}
        error {safe::interpCreate -accessPath} {no value given for parameter "-accessPath" (use -help for full usage) :
    -accessPath list () access path for the slave} NONE -tcl 8.6
        error {safe::interpCreate -accessPath} {no value given for parameter "-accessPath" (use -help for full usage) :
    -accessPath list () access path for the child} NONE -tcl 9.1
    }
    option -statics {
        value BOOL
        type boolean
        default 1
        summary {Says if the child can load the packages that are linked into the program.}
        description {The value is a flag of the state of the child, which `safe::interpConfigure` gives. ztcl has no static packages for `load`, so the flag changes no command.}
        example {safe::interpConfigure [safe::interpCreate -statics 0] -statics} {-statics 0}
        error {safe::interpCreate -statics maybe} {bad value "maybe" for parameter
    -statics boolean (true) loading of statically linked pkgs} NONE
    }
    option -noStatics {
        type flag
        summary {Sets -statics to 0.}
        description {The same as `-statics 0`.}
        example {safe::interpConfigure [safe::interpCreate -noStatics] -statics} {-statics 0}
        noerrors {A flag has no value to check.}
    }
    option -nested {
        value BOOL
        type boolean
        default 0
        summary {Says if the child can load packages into its own children.}
        description {The value is a flag of the state of the child, which `safe::interpConfigure` gives. A safe child of ztcl has no visible `interp`, so the flag changes no command.}
        example {safe::interpConfigure [safe::interpCreate -nested 1] -nested} {-nested 1}
        error {safe::interpCreate -nested maybe} {bad value "maybe" for parameter
    -nested boolean (false) nested loading} NONE
    }
    option -nestedLoadOk {
        type flag
        summary {Sets -nested to 1.}
        description {The same as `-nested 1`.}
        example {safe::interpConfigure [safe::interpCreate -nestedLoadOk] -nested} {-nested 1}
        noerrors {A flag has no value to check.}
    }
    option -deleteHook {
        value SCRIPT
        type script
        default {{}}
        summary {Gives a command that runs before the child is deleted.}
        description {`safe::interpDelete` and `exit` in the child run SCRIPT with the name of the child as one more word, in the parent, and then delete the child. With an empty SCRIPT, no command runs before the delete.}
        example {proc gone {c} {set ::last $c}; set c [safe::interpCreate -deleteHook gone]; interp eval $c exit; expr {$::last eq $c}} 1
        noerrors {Each text is a valid script, and an error of the script comes when it runs.}
    }
    option -autoPath {
        value LIST
        type {list of folders}
        tcl 9.1
        since 1.0.0-beta.18
        summary {Gives the folders of the `auto_path` of the child.}
        description {The child gets the token of each folder of LIST that is in its access path, in order. A folder that is not in the access path is left out, because the child cannot read it.}
        example {set c [safe::interpCreate -accessPath {/a /b} -autoPath {/b}]; interp eval $c {set auto_path}} {{$p(:1:)}}
        error {safe::interpCreate -autoPath} {no value given for parameter "-autoPath" (use -help for full usage) :
    -autoPath list () ::auto_path for the child} NONE
    }
    example {set c [safe::interpCreate -accessPath {/a /b}]; safe::interpFindInAccessPath $c /b} {$p(:1:)}
    example {interp eval $c {expr {6 * 7}}} 42
    example {interp issafe $c} 1
    example {file mkdir lib; set f [open lib/hi.tcl w]; puts $f {set greeting hello}; close $f; set s [safe::interpCreate -accessPath [list [file join [pwd] lib]]]; interp eval $s {source [file join [lindex $auto_path 0] hi.tcl]}} hello -tcl 8.6
    example {file mkdir lib; set f [open lib/hi.tcl w]; puts $f {set greeting hello}; close $f; set l [file join [pwd] lib]; set s [safe::interpCreate -accessPath [list $l] -autoPath [list $l]]; interp eval $s {source [file join [lindex $auto_path 0] hi.tcl]}} hello -tcl 9.1
    example {catch {interp eval $s {source /etc/passwd}} m; set m} {permission denied}
    example {interp eval $s {glob -directory [lindex $auto_path 0] *.tcl}} {{$p(:0:)/hi.tcl}} -note {glob gives the paths with the token.}
    example {interp eval $s exit; interp exists $s} 0
    error {safe::interpCreate interp0} {interpreter named "interp0" already exists, cannot create} NONE
    error {safe::interpCreate -nested 1 n1} {too many arguments (unexpected argument(s): n1), usage:
    Var/FlagName  Type     Value   Help
    ------------  ----     -----   ----
    (-help                         gives this help)
    ?slave?       name     ()      name of the slave (optional)
    -accessPath   list     ()      access path for the slave
    -noStatics    boolflag (false) prevent loading of statically linked pkgs
    -statics      boolean  (true)  loading of statically linked pkgs
    -nestedLoadOk boolflag (false) allow nested loading
    -nested       boolean  (false) nested loading
    -deleteHook   script   ()      delete hook} NONE -tcl 8.6 -note {CHILD must come before the options.}
    error {safe::interpCreate -nested 1 n1} {too many arguments (unexpected argument(s): n1), usage:
    Var/FlagName  Type     Value   Help
    ------------  ----     -----   ----
    (-help                         gives this help)
    ?child?       name     ()      name of the child (optional)
    -accessPath   list     ()      access path for the child
    -noStatics    boolflag (false) prevent loading of statically linked pkgs
    -statics      boolean  (true)  loading of statically linked pkgs
    -nestedLoadOk boolflag (false) allow nested loading
    -nested       boolean  (false) nested loading
    -deleteHook   script   ()      delete hook
    -autoPath     list     ()      ::auto_path for the child} NONE -tcl 9.1 -note {CHILD must come before the options.}
    error {set e [safe::interpCreate]; interp eval $e {exit 3}} {wrong # args: should be "exit"} {TCL WRONGARGS} -note {exit in the child has no code argument. The message names the alias, as in Tcl.}

    subcommand interpInit {
        synopsis {safe::interpInit CHILD ?-accessPath LIST? ?-statics BOOL? ?-noStatics? ?-nested BOOL? ?-nestedLoadOk? ?-deleteHook SCRIPT?}
        summary {Gives an interpreter that exists the aliases and the access path of a safe child.}
        description {
            The command `safe::interpInit`. It sets up the interpreter CHILD as `safe::interpCreate` sets up a new child: the aliases, the tokens of the access path, and the options. It does not make CHILD safe, so `interp issafe` gives what it gave before. A second call on the same child sets it up again.

            The options are the options of `safe::interpCreate`.
        }
        returns {The name of the child.}
        see {safe::interpCreate {interp create}}
        argument CHILD {
            type {interpreter path}
            summary {The interpreter to set up, which must exist.}
        }
        example {interp create p; safe::interpInit p -accessPath {/x}} p
        example {safe::interpConfigure p -accessPath} {-accessPath /x}
        example {interp issafe p} 0
        error {safe::interpInit nope} {"nope" is not an interpreter} NONE

        option -accessPath {
            value LIST
            type {list of folders}
            summary {Gives the folders that the child can read files from.}
            description {The child gets a token for each folder, in order, as `safe::interpCreate` does.}
            example {interp create q; safe::interpInit q -accessPath {/y /z}; safe::interpConfigure q -accessPath} {-accessPath {/y /z}}
            error {safe::interpInit p -accessPath} {no value given for parameter "-accessPath" (use -help for full usage) :
    -accessPath list () access path for the slave} NONE -tcl 8.6
            error {safe::interpInit p -accessPath} {no value given for parameter "-accessPath" (use -help for full usage) :
    -accessPath list () access path for the child} NONE -tcl 9.1
        }
        option -statics {
            value BOOL
            type boolean
            summary {Says if the child can load the packages that are linked into the program.}
            description {The value is a flag of the state of the child, which `safe::interpConfigure` gives.}
            example {interp create q1; safe::interpInit q1 -statics 0; safe::interpConfigure q1 -statics} {-statics 0}
            error {safe::interpInit p -statics maybe} {bad value "maybe" for parameter
    -statics boolean (true) loading of statically linked pkgs} NONE
        }
        option -noStatics {
            type flag
            summary {Sets -statics to 0.}
            description {The same as `-statics 0`.}
            example {interp create q2; safe::interpInit q2 -noStatics; safe::interpConfigure q2 -statics} {-statics 0}
            noerrors {A flag has no value to check.}
        }
        option -nested {
            value BOOL
            type boolean
            summary {Says if the child can load packages into its own children.}
            description {The value is a flag of the state of the child, which `safe::interpConfigure` gives.}
            example {interp create q3; safe::interpInit q3 -nested 1; safe::interpConfigure q3 -nested} {-nested 1}
            error {safe::interpInit p -nested maybe} {bad value "maybe" for parameter
    -nested boolean (false) nested loading} NONE
        }
        option -nestedLoadOk {
            type flag
            summary {Sets -nested to 1.}
            description {The same as `-nested 1`.}
            example {interp create q4; safe::interpInit q4 -nestedLoadOk; safe::interpConfigure q4 -nested} {-nested 1}
            noerrors {A flag has no value to check.}
        }
        option -deleteHook {
            value SCRIPT
            type script
            summary {Gives a command that runs before the child is deleted.}
            description {`safe::interpDelete` runs SCRIPT with the name of the child as one more word, in the parent, and then deletes the child.}
            example {proc gone2 {c} {set ::last2 $c}; interp create q5; safe::interpInit q5 -deleteHook gone2; safe::interpDelete q5; set ::last2} q5
            noerrors {Each text is a valid script, and an error of the script comes when it runs.}
        }
    }

    subcommand interpConfigure {
        synopsis {safe::interpConfigure CHILD}
        synopsis {safe::interpConfigure CHILD OPTION}
        synopsis {safe::interpConfigure CHILD OPTION VALUE ?OPTION VALUE ...?}
        summary {Reads or changes the options of a safe child.}
        description {
            The command `safe::interpConfigure`. With only CHILD, gives each option and its value: `-accessPath`, `-statics`, `-nested`, and `-deleteHook`. With one OPTION, gives that option and its value. With values, sets the options and gives an empty string.

            A new `-accessPath` gives the child new tokens and a new `auto_path`. CHILD must be a child of `safe::interpCreate` or `safe::interpInit`.
        }
        returns {A list of options and values, or an empty string for a change.}
        see {safe::interpCreate {safe::interpCreate interpAddToAccessPath}}
        argument CHILD {
            type {interpreter path}
            summary {The safe child.}
        }
        argument OPTION {
            type string
            optional
            values {-accessPath -statics -nested -deleteHook}
            summary {An option of `safe::interpCreate`.}
        }
        example {set c [safe::interpCreate -accessPath {/a}]; safe::interpConfigure $c} {-accessPath /a -statics 1 -nested 0 -deleteHook {}} -tcl 8.6
        example {set c [safe::interpCreate -accessPath {/a}]; safe::interpConfigure $c} {-accessPath /a -statics 1 -nested 0 -deleteHook {} -autoPath {}} -tcl 9.1
        example {safe::interpConfigure $c -statics} {-statics 1}
        example {safe::interpConfigure $c -accessPath {/a /b}; interp eval $c {set auto_path}} {{$p(:0:)} {$p(:1:)}} -tcl 8.6
        example {safe::interpConfigure $c -accessPath {/a /b}; interp eval $c {set auto_path}} {} -tcl 9.1 -note {The `auto_path` of the child comes from `-autoPath`.}
        error {safe::interpConfigure $c -bogus} {bad flag "-bogus", must be one of
    -accessPath   list     ()      access path for the slave
    -noStatics    boolflag (false) prevent loading of statically linked pkgs
    -statics      boolean  (true)  loading of statically linked pkgs
    -nestedLoadOk boolflag (false) allow nested loading
    -nested       boolean  (false) nested loading
    -deleteHook   script   ()      delete hook} NONE -tcl 8.6
        error {safe::interpConfigure $c -bogus} {bad flag "-bogus", must be one of
    -accessPath   list     ()      access path for the child
    -noStatics    boolflag (false) prevent loading of statically linked pkgs
    -statics      boolean  (true)  loading of statically linked pkgs
    -nestedLoadOk boolflag (false) allow nested loading
    -nested       boolean  (false) nested loading
    -deleteHook   script   ()      delete hook
    -autoPath     list     ()      ::auto_path for the child} NONE -tcl 9.1
        error {safe::interpConfigure nope} {"nope" is not an interpreter managed by ::safe::} NONE
    }

    subcommand interpDelete {
        synopsis {safe::interpDelete CHILD}
        summary {Runs the delete hook of a safe child and deletes the child.}
        description {The command `safe::interpDelete`. It runs the `-deleteHook` script of CHILD with the name of the child as one more word, removes the state of the package for it, and deletes it. A CHILD that does not exist gives no error. The alias `exit` of a safe child calls this command.}
        returns {An empty string.}
        see {safe::interpCreate {interp delete}}
        argument CHILD {
            type {interpreter path}
            summary {The safe child.}
        }
        example {proc hook {c} {set ::hooked $c}; safe::interpCreate h1 -deleteHook hook; safe::interpDelete h1; set ::hooked} h1
        example {interp exists h1} 0
        example {safe::interpDelete nope} {}
        error {safe::interpDelete} {wrong # args: should be "safe::interpDelete child"} {TCL WRONGARGS}
    }

    subcommand interpAddToAccessPath {
        synopsis {safe::interpAddToAccessPath CHILD FOLDER}
        summary {Adds a folder to the access path of a safe child and gives its token.}
        description {The command `safe::interpAddToAccessPath`. It adds FOLDER at the end of the access path of CHILD and gives its token, such as `$p(:2:)`. A FOLDER that is in the path already gives its token, and the path does not change.}
        returns {The token of the folder.}
        see {{safe::interpCreate interpFindInAccessPath} {safe::interpCreate interpConfigure}}
        argument CHILD {
            type {interpreter path}
            summary {The safe child.}
        }
        argument FOLDER {
            type {folder path}
            summary {The folder to add.}
        }
        example {set c [safe::interpCreate -accessPath {/a /b}]; safe::interpAddToAccessPath $c /c} {$p(:2:)}
        example {safe::interpAddToAccessPath $c /a} {$p(:0:)}
        example {safe::interpConfigure $c -accessPath} {-accessPath {/a /b /c}}
        error {safe::interpAddToAccessPath nope /x} {"nope" is not an interpreter managed by ::safe::} NONE
        error {safe::interpAddToAccessPath} {wrong # args: should be "safe::interpAddToAccessPath child path"} {TCL WRONGARGS}
    }

    subcommand interpFindInAccessPath {
        synopsis {safe::interpFindInAccessPath CHILD FOLDER}
        summary {Gives the token of a folder of the access path of a safe child.}
        description {The command `safe::interpFindInAccessPath`. It gives the token of FOLDER in the access path of CHILD. A script of the parent gives the token to the child, which uses it in place of the folder.}
        returns {The token of the folder.}
        see {{safe::interpCreate interpAddToAccessPath}}
        argument CHILD {
            type {interpreter path}
            summary {The safe child.}
        }
        argument FOLDER {
            type {folder path}
            summary {A folder of the access path.}
        }
        example {set c [safe::interpCreate -accessPath {/a /b}]; safe::interpFindInAccessPath $c /b} {$p(:1:)}
        error {safe::interpFindInAccessPath $c /zz} {/zz not found in access path} NONE
        error {safe::interpFindInAccessPath nope /x} {"nope" is not an interpreter managed by ::safe::} NONE
        error {safe::interpFindInAccessPath} {wrong # args: should be "safe::interpFindInAccessPath child path"} {TCL WRONGARGS}
    }

    subcommand setLogCmd {
        synopsis {safe::setLogCmd ?CMD ...?}
        summary {Reads or sets the command that gets the messages of the checks of the safe children.}
        description {
            The command `safe::setLogCmd`. With no CMD, gives the log command, an empty string at the start. With CMD words, sets the log command to them. The package then calls it with one more word, a message, for each path that an alias refuses and for the other events of the checks. An empty CMD turns the log off.
        }
        returns {The log command, or an empty string for a change.}
        see {safe::interpCreate}
        argument CMD {
            type {command prefix}
            optional
            repeats
            summary {The words of the log command.}
        }
        example {safe::setLogCmd} {}
        example {proc lg {m} {lappend ::logs $m}; safe::setLogCmd lg; safe::setLogCmd} lg
        example {set c [safe::interpCreate]; catch {interp eval $c {source /zz/x.tcl}}; lindex $::logs end} {ERROR for slave interp0 : "/zz/x.tcl": not in access_path} -tcl 8.6
        example {set c [safe::interpCreate]; catch {interp eval $c {source /zz/x.tcl}}; lindex $::logs end} {ERROR for child interp0 : "/zz/x.tcl": not in access_path} -tcl 9.1
        noerrors {Each list of words is a valid log command, and an error of the command comes when it runs.}
    }
}
