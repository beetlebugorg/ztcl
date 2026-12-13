# The command reference: package. The format is in
# docs/dev/reference-format.md.

command package {
    area interps
    since 1.0.0-beta.1
    synopsis {package SUBCOMMAND ?ARG ...?}
    summary {Loads packages by name and version, and compares version numbers.}
    description {
        The commands of packages. A package is a name with a version, such as `ztcl::json 1.0`. `package provide` says that a package is loaded, `package ifneeded` gives the script that loads a version of a package, and `package require` loads a package that fits the requirements and gives its version.

        Each interpreter has a small `package` with five subcommands: `names`, `present`, `provide`, `require`, and `versions`. `require` loads only the built-in modules of the build, such as `ztcl::json`, from memory, and the packages that a script provides itself. It reads no file.

        The capability `package` gives the full command, with `forget`, `ifneeded`, `prefer`, `unknown`, `vcompare`, and `vsatisfies`. It also gives the library commands of Tcl: `auto_path`, the handler [tclPkgUnknown](cmd:tclPkgUnknown) that reads the `pkgIndex.tcl` file of each folder of `auto_path` and of each folder in it, the Tcl modules of [tcl::tm::path](cmd:tcl::tm::path), and [auto_load](cmd:auto_load). A search of the folders needs the capability `file` when it runs. With no `file`, it finds no package.

        A version is a list of integers with a dot between each two, such as `1.2.3`. In place of a dot, `a` marks an alpha release and `b` a beta release: `2.0b1` comes before `2.0`. A requirement is `MIN` (a version from MIN up to the next major version), `MIN-` (each version from MIN), or `MIN-MAX` (from MIN up to MAX, without MAX itself). A unique prefix of a subcommand is the subcommand: `package pres` is `package present`.
    }
    returns {The result of the subcommand.}
    see {tclPkgUnknown tcl::tm::path pkg_mkIndex source}
    release {The error of an `ifneeded` script that fails is the message of the script, in Tcl 8.6 and 9.1. A script that provides no version gives `attempt to provide package NAME VERSION failed: package NAME VERSION not provided` in Tcl 8.6, and `attempt to provide package NAME VERSION failed: no version of package NAME provided` in Tcl 9.1.}
    example {package require ztcl::json} 1.0
    example {package provide jot 0.1.0; package present jot} 0.1.0
    example {package require Tcl 8.6-} 9.1.0 -tcl 9.1
    example {package require Tcl 8.6-} 8.6.16 -tcl 8.6
    example {package pres Tcl 8} 8.6.16 -tcl 8.6 -note {A unique prefix of a subcommand is the subcommand.}
    error {package bogus} {bad option "bogus": must be names, present, provide, require, or versions} {TCL LOOKUP INDEX option} -note {With no capability, the command has five subcommands.}
    error {package} {wrong # args: should be "package option ?arg ...?"} {TCL WRONGARGS}

    subcommand require {
        synopsis {package require NAME ?REQUIREMENT ...?}
        synopsis {package require -exact NAME VERSION}
        summary {Loads a package that fits the requirements and gives its version.}
        description {
            Gives the version of the package NAME. A package that is loaded must fit at least one REQUIREMENT, or the result is an error. A package that is not loaded is loaded first: the command runs the `ifneeded` script of the best version that fits. With no `ifneeded` script for the name, it runs the command of `package unknown`, and then looks again.

            The best version is the highest one. With `package prefer stable`, the default, a stable version comes before each alpha or beta version. The script must call `package provide` with the same version, or the result is an error.

            With no REQUIREMENT, each version fits. With two or more, a version fits when it fits one of them.
        }
        returns {The version of the package.}
        see {{package provide} {package present} {package ifneeded} {package vsatisfies}}
        argument NAME {
            type {package name}
            summary {The name of the package.}
        }
        argument REQUIREMENT {
            type {version requirement}
            optional
            repeats
            summary {A requirement: `MIN`, `MIN-`, or `MIN-MAX`.}
        }
        example {package require ztcl::json} 1.0
        example {package require ztcl::json 1.0} 1.0
        example {package provide jot 1.0; package require jot 1.0-} 1.0
        example {package provide k 2.0; package require k 1-} 2.0 -note {With a dash, the next major version also fits.}
        example {package provide m 1.0; package require m 0.5-0.9 1.0} 1.0 -note {The version fits the second requirement.}
        error {package require nosuch} {can't find package nosuch} {TCL PACKAGE UNFOUND}
        error {package provide jot 1.0; package require jot 2} {version conflict for package "jot": have 1.0, need 2} {TCL PACKAGE VERSIONCONFLICT}
        error {package require jot x} {expected version number but got "x"} {TCL VALUE VERSION}
        error {package require} {wrong # args: should be "package require ?-exact? package ?requirement ...?"} {TCL WRONGARGS}
        option -exact {
            type flag
            summary {Requires one exact version.}
            description {The version of the package must be equal to VERSION in the order of `package vcompare`, so `1` and `1.0` are equal. With `-exact`, the command needs exactly one VERSION.}
            example {package require -exact ztcl::json 1} 1.0
            error {package require -exact nosuch 1.0} {can't find package nosuch exactly 1.0} {TCL PACKAGE UNFOUND}
            error {package require -exact Tcl 8.6} {version conflict for package "Tcl": have 9.1.0, need exactly 8.6} {TCL PACKAGE VERSIONCONFLICT} -tcl 9.1
            error {package require -exact nosuch} {wrong # args: should be "package require ?-exact? package ?requirement ...?"} {TCL WRONGARGS}
        }
    }

    subcommand provide {
        synopsis {package provide NAME ?VERSION?}
        summary {Says that a version of a package is loaded, or gives the loaded version.}
        description {
            With VERSION, the package NAME is loaded with that version, and the result is an empty string. The script of `package ifneeded` calls it at its end. A second call with the same version is no error. A second call with another version is an error.

            With no VERSION, the result is the version of the package, or an empty string when it is not loaded. It loads no package.
        }
        returns {An empty string, or the version with no VERSION.}
        see {{package require} {package present}}
        argument NAME {
            type {package name}
            summary {The name of the package.}
        }
        argument VERSION {
            type version
            optional
            summary {The version that is loaded.}
        }
        example {package provide jot 0.1.0} {}
        example {package provide jot 0.1.0; package provide jot} 0.1.0
        example {package provide nojot} {}
        error {package provide jot 0.1.0; package provide jot 0.2} {conflicting versions provided for package "jot": 0.1.0, then 0.2} {TCL PACKAGE VERSIONCONFLICT}
        error {package provide jot x.y} {expected version number but got "x.y"} {TCL VALUE VERSION}
    }

    subcommand present {
        synopsis {package present NAME ?REQUIREMENT ...?}
        synopsis {package present -exact NAME VERSION}
        summary {Gives the version of a loaded package, or an error when it is not loaded.}
        description {
            Gives the version of the package NAME when it is loaded and fits a REQUIREMENT, as `package require` checks it. It loads no package: a package that is not loaded is an error.
        }
        returns {The version of the package.}
        see {{package require} {package provide}}
        argument NAME {
            type {package name}
            summary {The name of the package.}
        }
        argument REQUIREMENT {
            type {version requirement}
            optional
            repeats
            summary {A requirement: `MIN`, `MIN-`, or `MIN-MAX`.}
        }
        example {package provide jot 0.1.0; package present jot} 0.1.0
        example {package provide jot 0.1.0; package present jot 0} 0.1.0
        example {package present Tcl} 9.1.0 -tcl 9.1
        error {package present nosuch} {package nosuch is not present} {TCL PACKAGE UNFOUND}
        error {package provide jot 0.1.0; package present jot 1.0} {version conflict for package "jot": have 0.1.0, need 1.0} {TCL PACKAGE VERSIONCONFLICT}
        error {package present} {wrong # args: should be "package present ?-exact? package ?requirement ...?"} {TCL WRONGARGS}
        option -exact {
            type flag
            summary {Requires one exact version.}
            description {The loaded version must be equal to VERSION in the order of `package vcompare`, so `0.1` and `0.1.0` are equal. With `-exact`, the command needs exactly one VERSION.}
            example {package provide jot 0.1.0; package present -exact jot 0.1} 0.1.0
            error {package provide jot 0.1.0; package present -exact jot} {wrong # args: should be "package present ?-exact? package ?requirement ...?"} {TCL WRONGARGS}
        }
    }

    subcommand names {
        synopsis {package names}
        summary {Gives the names of the packages that are loaded or that have an ifneeded script.}
        description {
            Gives a list of the name of each package that is loaded or that has an `ifneeded` script, in no set order. It has `Tcl` and the name of each built-in module of the build. It does not search `auto_path`: a package of a `pkgIndex.tcl` file that no `package require` read is not in it.
        }
        returns {A list of package names.}
        see {{package versions} {package present}}
        example {expr {"Tcl" in [package names]}} 1
        example {package provide jot 1.0; expr {"jot" in [package names]}} 1
        example {expr {"ztcl::json" in [package names]}} 1
        error {package names x} {wrong # args: should be "package names"} {TCL WRONGARGS}
    }

    subcommand versions {
        synopsis {package versions NAME}
        summary {Gives the versions of a package that have an ifneeded script.}
        description {
            Gives a list of each version of the package NAME that has an `ifneeded` script, in the order of the calls. A version that `package provide` gave with no `ifneeded` script is not in it, and a name with no version gives an empty list. A built-in module has its version.
        }
        returns {A list of versions, maybe empty.}
        see {{package ifneeded} {package names}}
        argument NAME {
            type {package name}
            summary {The name of the package.}
        }
        example {package versions ztcl::json} 1.0
        example {package provide jot 1.0; package versions jot} {} -note {provide alone gives no ifneeded script.}
        error {package versions} {wrong # args: should be "package versions package"} {TCL WRONGARGS}
    }

    subcommand ifneeded {
        synopsis {package ifneeded NAME VERSION ?SCRIPT?}
        summary {Sets or gives the script that loads a version of a package.}
        description {
            With SCRIPT, `package require` runs SCRIPT at the global level to load version VERSION of NAME. The script must end with `package provide NAME VERSION`. A second call for the same version replaces the script. A `pkgIndex.tcl` file is a list of such calls.

            With no SCRIPT, the result is the script of that version, or an empty string when it has none. A built-in module has an empty script, since it loads from memory.

            It needs the capability `package`.
        }
        returns {An empty string, or the script with no SCRIPT.}
        capability package
        flags {--allow package}
        see {{package require} {package versions} pkg_mkIndex}
        argument NAME {
            type {package name}
            summary {The name of the package.}
        }
        argument VERSION {
            type version
            summary {The version that the script loads.}
        }
        argument SCRIPT {
            type script
            optional
            summary {The script that loads the version.}
        }
        example {package ifneeded foo 1.0 {package provide foo 1.0}} {}
        example {package ifneeded foo 1.0} {package provide foo 1.0}
        example {package require foo} 1.0
        example {package ifneeded foo 2.0} {}
        error {package ifneeded bar 1.0 {set ::x 1}; package require bar} {attempt to provide package bar 1.0 failed: package bar 1.0 not provided} {TCL PACKAGE UNPROVIDED} -tcl 8.6 -note {The script does not call package provide.}
        error {package ifneeded bar 1.0 {set ::x 1}; package require bar} {attempt to provide package bar 1.0 failed: no version of package bar provided} {TCL PACKAGE UNPROVIDED} -tcl 9.1
        error {package ifneeded u 1.0 {package provide u 1.1}; package require u} {attempt to provide package u 1.0 failed: package u 1.1 provided instead} {TCL PACKAGE WRONGVERSION}
        error {package ifneeded baz 1.0 {error boom}; package require baz} boom NONE
        error {package ifneeded foo x {}} {expected version number but got "x"} {TCL VALUE VERSION}
        error {package ifneeded foo} {wrong # args: should be "package ifneeded package version ?script?"} {TCL WRONGARGS}
    }

    subcommand files {
        synopsis {package files NAME}
        summary {Gives the files that the last load of a package read.}
        description {
            Gives the files of the last load of the package NAME by `package require`: the file of the script that called `package ifneeded` for the version, if a file did, then each file that the `ifneeded` script read with `source`, by the name that `source` got. A file of another package that the load requires goes to that package. A file that `source` cannot read is not in the list. `package forget` clears the list. A name that is not a package gives an empty list, as does the package `Tcl`.

            It needs the capability `package`.
        }
        returns {A list of file names.}
        capability package
        flags {--allow package}
        tcl 9.1
        see {{package require} {package ifneeded} source}
        argument NAME {
            type {package name}
            summary {The package.}
        }
        example {set want [expr {[info script] eq "" ? {} : [list [info script]]}]; package ifneeded foo 1.0 {package provide foo 1.0}; package require foo; expr {[package files foo] eq $want}} 1 -note {The list has the file of the script that called `package ifneeded`, if a file did, and the `ifneeded` script read no file.}
        example {package files nosuch} {}
        error {package files} {wrong # args: should be "package files package"} {TCL WRONGARGS}
    }

    subcommand forget {
        synopsis {package forget ?NAME ...?}
        summary {Forgets the loaded version and the ifneeded scripts of packages.}
        description {
            Removes each package NAME: its loaded version and each of its `ifneeded` scripts. The commands that the package made stay. A later `package require` loads the package again. A name that is not a package is no error, and a call with no NAME changes no package.

            It needs the capability `package`.
        }
        returns {An empty string.}
        capability package
        flags {--allow package}
        see {{package require} {package ifneeded}}
        argument NAME {
            type {package name}
            optional
            repeats
            summary {A package to forget.}
        }
        example {package ifneeded foo 1.0 {package provide foo 1.0}; package forget foo; package versions foo} {}
        example {package require ztcl::json; package forget ztcl::json; package provide ztcl::json} {}
        example {package forget nosuch} {}
        noerrors {Each name is valid, also a name that is not a package.}
    }

    subcommand vcompare {
        synopsis {package vcompare VERSION1 VERSION2}
        summary {Compares two version numbers.}
        description {
            Gives -1 when VERSION1 comes before VERSION2, 0 when they are equal, and 1 when it comes after. The parts compare as integers, so `1.10` comes after `1.2`. A missing part counts as 0, so `1` and `1.0` are equal. An alpha comes before a beta of the same number, and a beta before the release.

            It needs the capability `package`.
        }
        returns {-1, 0, or 1.}
        capability package
        flags {--allow package}
        see {{package vsatisfies}}
        argument VERSION1 {
            type version
            summary {The first version.}
        }
        argument VERSION2 {
            type version
            summary {The second version.}
        }
        example {package vcompare 1.2 1.10} -1
        example {package vcompare 1.0 1} 0
        example {package vcompare 2a1 2b1} -1
        example {package vcompare 2.0 2b1} 1
        error {package vcompare 1.x 2} {expected version number but got "1.x"} {TCL VALUE VERSION}
        error {package vcompare 1} {wrong # args: should be "package vcompare version1 version2"} {TCL WRONGARGS}
    }

    subcommand vsatisfies {
        synopsis {package vsatisfies VERSION REQUIREMENT ?REQUIREMENT ...?}
        summary {Tests whether a version fits one of the requirements.}
        description {
            Gives 1 when VERSION fits at least one REQUIREMENT, and else 0. `MIN` fits a version from MIN up to the next major version, `MIN-` each version from MIN, and `MIN-MAX` a version from MIN up to MAX, without MAX. A MIN-MAX with the same MIN and MAX fits only that version. As in Tcl, a stable bound has `a0` added: `2` is the range from `2a0` to `3a0`, so the alphas and the betas of 2 fit it and those of 3 do not.

            It needs the capability `package`.
        }
        returns {1 or 0.}
        capability package
        flags {--allow package}
        see {{package vcompare} {package require}}
        argument VERSION {
            type version
            summary {The version to test.}
        }
        argument REQUIREMENT {
            type {version requirement}
            repeats
            summary {A requirement: `MIN`, `MIN-`, or `MIN-MAX`.}
        }
        example {package vsatisfies 1.2 1.0} 1
        example {package vsatisfies 2.0 1.0} 0
        example {package vsatisfies 2.0 1.0-} 1
        example {package vsatisfies 1.5 1.2-2.0} 1
        example {package vsatisfies 2.0 1.2-2.0} 0
        example {package vsatisfies 1.5 2 1} 1
        example {package vsatisfies 2.0b1 2} 1
        example {package vsatisfies 3.0a1 2} 0
        example {package vsatisfies 1.5 1.5-1.5} 1
        error {package vsatisfies 1.5 x} {expected version number but got "x"} {TCL VALUE VERSION}
        error {package vsatisfies 1.5} {wrong # args: should be "package vsatisfies version ?requirement ...?"} {TCL WRONGARGS}
    }

    subcommand prefer {
        synopsis {package prefer ?latest|stable?}
        summary {Sets or gives which versions package require picks first.}
        description {
            With `stable`, the default, `package require` picks the highest stable version that fits, and an alpha or a beta version only when no stable version fits. With `latest` it picks the highest version that fits, also an alpha or a beta.

            The preference can go from `stable` to `latest`, and not back: `package prefer stable` after `latest` keeps `latest`, with no error. With an environment variable `TCL_PKG_PREFER_LATEST`, of any value, the preference starts at `latest`. With no argument, the result is the preference.

            It needs the capability `package`.
        }
        returns {The preference after the call: `stable` or `latest`.}
        capability package
        flags {--allow package}
        see {{package require}}
        argument PREFERENCE {
            type word
            optional
            values {latest stable}
            choice latest {Picks the highest version, also an alpha or a beta.}
            choice stable {Picks a stable version first.}
            summary {The new preference.}
        }
        example {package prefer} stable
        example {package ifneeded q 1.0 {package provide q 1.0}; package ifneeded q 2.0b1 {package provide q 2.0b1}; package require q} 1.0
        example {package prefer latest} latest
        example {package ifneeded r 1.0 {package provide r 1.0}; package ifneeded r 2.0b1 {package provide r 2.0b1}; package require r} 2.0b1
        example {package prefer stable} latest -note {The preference does not go back to stable.}
        error {package prefer bogus} {bad preference "bogus": must be latest or stable} {TCL LOOKUP INDEX preference}
    }

    subcommand unknown {
        synopsis {package unknown ?COMMAND?}
        summary {Sets or gives the command that runs for a package with no ifneeded script.}
        description {
            `package require` runs COMMAND, with the name and the requirements of the package as more words, when no `ifneeded` script fits. The command can call `package ifneeded`, and `package require` then looks again. An empty COMMAND turns the handler off.

            With no argument, the result is the command. In an interpreter with the capability `package`, it is the handler of Tcl modules, `::tcl::tm::UnknownHandler`, around [tclPkgUnknown](cmd:tclPkgUnknown).

            It needs the capability `package`.
        }
        returns {An empty string, or the command with no argument.}
        capability package
        flags {--allow package}
        see {tclPkgUnknown tcl::tm::path {package require}}
        argument COMMAND {
            type {command prefix}
            optional
            summary {The command to run.}
        }
        example {package unknown} {::tcl::tm::UnknownHandler ::tclPkgUnknown}
        example {package unknown {apply {{n args} {package ifneeded $n 3.0 [list package provide $n 3.0]}}}; package require zz} 3.0
        example {package unknown {}; package unknown} {}
        error {package unknown a b} {wrong # args: should be "package unknown ?command?"} {TCL WRONGARGS}
        error {package bogus} {bad option "bogus": must be forget, ifneeded, names, prefer, present, provide, require, unknown, vcompare, versions, or vsatisfies} {TCL LOOKUP INDEX option} -note {With the capability, the command has eleven subcommands.} -tcl 8.6
        error {package bogus} {bad option "bogus": must be files, forget, ifneeded, names, prefer, present, provide, require, unknown, vcompare, versions, or vsatisfies} {TCL LOOKUP INDEX option} -note {Tcl 9.1 adds `files`.} -tcl 9.1
    }
}
