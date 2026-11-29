# The command reference: pkg_mkIndex. The format is in
# docs/dev/reference-format.md.

command pkg_mkIndex {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package,interp,file,channels}
    setup {
        # Writes a file, and makes its folder.
        proc w {path text} {file mkdir [file dirname $path]; set f [open $path w]; puts -nonewline $f $text; close $f}
        # Gives the last line of a file.
        proc last {path} {set f [open $path]; set t [string trim [read $f]]; close $f; lindex [split $t \n] end}
    }
    synopsis {pkg_mkIndex ?-direct? ?-lazy? ?-load PATTERN? ?-verbose? ?--? DIR ?PATTERN ...?}
    synopsis {pkg::create -name NAME -version VERSION ?-source FILE ...? ?-load FILE ...?}
    summary {Writes the pkgIndex.tcl file of a folder of packages.}
    description {
        Writes the file `pkgIndex.tcl` in the folder DIR, for [tclPkgUnknown](cmd:tclPkgUnknown) and `package require`. Each file of DIR that matches a glob PATTERN goes into a new child interpreter. The default patterns are `*.tcl` and `*` with the extension of `info sharedlibextension`, and the file `pkgIndex.tcl` itself is skipped. The child sources the file, or loads a file of a shared library, and notes each package that the file provides with `package provide` and each command that it makes. The index has a line `package ifneeded` for each package, with the files of that package.

        A `package require` in a file loads the package in the child, and its commands are not commands of the file. A required package that the child cannot find is no error. A file that fails goes again after the others, with the packages that the other files provide, until a round finds no new file. A file that still fails is not in the index.

        `pkg::create` gives one line of such an index, the `package ifneeded` command of a package. Each `-source FILE` or `-load FILE` is a script that sources or loads `[file join $dir FILE]`. A value `{FILE COMMANDS}` with a list of commands is the lazy form: the script is a call of `tclPkgSetup` with each such file.

        The commands exist with the capability `package`, and `pkg_mkIndex` needs `interp`, `file`, and `channels` when it runs. The setup of the examples makes the procs `w`, which writes a file, and `last`, which gives the last line of a file.
    }
    returns {An empty string. `pkg::create` gives the line of the index.}
    names {pkg::create tcl::Pkg::CompareExtension tcl::Pkg::Index}
    see {tclPkgUnknown {package ifneeded} auto_mkindex auto_load}
    argument DIR {
        type {folder path}
        summary {The folder of the files and of the index.}
    }
    argument PATTERN {
        type {glob pattern}
        optional
        repeats
        summary {The files of DIR to index; by default `*.tcl` and the files of shared libraries.}
    }
    example {
        w lib/jot/jot.tcl "proc say {} {return hi}\npackage provide jot 1.2\n"
        pkg_mkIndex lib/jot
        last lib/jot/pkgIndex.tcl
    } {package ifneeded jot 1.2 [list source [file join $dir jot.tcl]]}
    example {
        lappend auto_path [file join [pwd] lib]
        package require jot
    } 1.2
    example {
        w lib/two/a.tcl "package provide a 1.0\n"
        w lib/two/b.tcl "package provide b 2.0\n"
        pkg_mkIndex lib/two *.tcl
        last lib/two/pkgIndex.tcl
    } {package ifneeded b 2.0 [list source [file join $dir b.tcl]]}
    example {pkg::create -name foo -version 1.0 -source foo.tcl} {package ifneeded foo 1.0 [list source [file join $dir foo.tcl]]}
    example {pkg::create -name foo -version 1.0 -load foo.so} {package ifneeded foo 1.0 [list load [file join $dir foo.so]]}
    example {pkg::create -name foo -version 1.0 -source {foo.tcl {a b}}} {package ifneeded foo 1.0 [list tclPkgSetup $dir foo 1.0 {{foo.tcl source {a b}}}]}
    error {pkg_mkIndex} {wrong # args: should be
pkg_mkIndex ?-direct? ?-lazy? ?-load pattern? ?-verbose? ?--? dir ?pattern ...?} NONE
    error {pkg_mkIndex -bogus lib} {unknown flag -bogus: should be
pkg_mkIndex ?-direct? ?-lazy? ?-load pattern? ?-verbose? ?--? dir ?pattern ...?} NONE
    error {file mkdir empty; pkg_mkIndex empty *.none} {no files matched glob pattern "*.none"} NONE
    error {pkg::create -name foo -version 1.0} {at least one of -load and -source must be given} NONE
    error {pkg::create -name foo} {value for "-version" missing: should be "::pkg::create -name packageName -version packageVersion ?-load {filename ?{procs}?}? ... ?-source {filename ?{procs}?}? ..."} NONE
    error {pkg::create -bogus x} {unknown option "x": should be "::pkg::create -name packageName -version packageVersion ?-load {filename ?{procs}?}? ... ?-source {filename ?{procs}?}? ..."} NONE -note {The message names the word after the bad option.}

    option -direct {
        type flag
        summary {Writes scripts that source or load the files at once; the default.}
        description {The `ifneeded` script of each package sources or loads each of its files when `package require` runs it.}
        example {
            w d/x.tcl "package provide x 1.0\n"
            pkg_mkIndex -direct d
            last d/pkgIndex.tcl
        } {package ifneeded x 1.0 [list source [file join $dir x.tcl]]}
        noerrors {A flag has no value to check.}
    }
    option -lazy {
        type flag
        summary {Writes scripts that load each file at the first call of one of its commands.}
        description {
            The `ifneeded` script of each package is a call of `tclPkgSetup`, which puts each command of the files in `auto_index` and provides the package. A file then loads at the first call of one of its commands, through `auto_load`. The commands of a file are its global commands and the commands that its namespaces export.
        }
        example {
            w z/z.tcl "namespace eval z {proc inner {} {}}\nproc zcmd {} {return z}\npackage provide z 1.0\n"
            pkg_mkIndex -lazy z
            last z/pkgIndex.tcl
        } {package ifneeded z 1.0 [list tclPkgSetup $dir z 1.0 {{z.tcl source zcmd}}]} -note {z::inner is not exported, so it is not in the index.}
        noerrors {A flag has no value to check.}
    }
    option -load {
        value PATTERN
        type {glob pattern}
        summary {Loads the packages of the interpreter that match a pattern in each child first.}
        description {Each package that is loaded in the interpreter of the call and whose name matches PATTERN, with no regard to case, is required in each child before the file. A file that needs such a package and does not require it can then be indexed.}
        example {
            package require ztcl::json
            w j/j.tcl "ztcl::json parse {\[1\]}\npackage provide j 1.0\n"
            pkg_mkIndex -load ztcl::* j
            last j/pkgIndex.tcl
        } {package ifneeded j 1.0 [list source [file join $dir j.tcl]]} -note {j.tcl calls ztcl::json with no package require. With no -load, the file fails in the child and is not in the index.}
        noerrors {Each text is a valid glob pattern.}
    }
    option -verbose {
        type flag
        summary {Writes a line on stderr for each file.}
        description {Writes the progress of each file with `tclLog`: `successful sourcing of FILE`, the packages that it provides, and `processed FILE`, or a warning with the error of a file that fails. The result does not change.}
        example {
            w v/v.tcl "package provide v 1.0\n"
            pkg_mkIndex -verbose v
        } {}
        noerrors {A flag has no value to check.}
    }
    option -- {
        type flag
        summary {Ends the options, so DIR can start with a dash.}
        description {The next word is DIR, also when it starts with `-`.}
        example {
            w -d/m.tcl "package provide m 1.0\n"
            pkg_mkIndex -- -d
            last -d/pkgIndex.tcl
        } {package ifneeded m 1.0 [list source [file join $dir m.tcl]]}
        noerrors {A flag has no value to check.}
    }
}
