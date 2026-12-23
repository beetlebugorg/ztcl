# The command reference: platform::generic. The format is in
# docs/dev/reference-format.md.

command platform::generic {
    area system
    since 1.0.0-beta.1
    capability package
    flags {--allow package}
    setup {package require platform}
    synopsis platform::generic
    summary {Gives the system and the CPU of the host as one identifier, such as linux-x86_64.}
    description {
        The platform package 1.0.19, with `package require platform`: names for the system and the CPU, for the folders of binary packages. `platform::generic` gives the identifier OS-CPU from the array `tcl_platform`.

        The OS part comes from the first word of `tcl_platform(os)`, as in Tcl: `win32` for `Windows NT`, or `cygwin` when `tcl_platform(platform)` is `unix`. Otherwise it is that word in lowercase, with `macosx` for Darwin, and `solaris`, `aix`, `hpux`, `freebsd`, `netbsd`, and `openbsd` for the names that start with them. The CPU part is `tcl_platform(machine)` in lowercase: `ix86` for a 32-bit Intel CPU, `x86_64` for `amd64`, `arm64` for `aarch64`, and `arm` for an arm64 Mac. A `-` in the CPU part becomes `_`.

        An interpreter of ztcl has the fixed values `ztcl` and `generic` in `tcl_platform(os)` and `tcl_platform(machine)`, so a script reads no fact of the host, and the identifier is `ztcl-generic`. A `ztcl` program with the name `tclsh` has the values of the host, such as `linux-x86_64`. The package needs the capability `package`.
    }
    returns {The identifier OS-CPU.}
    see {package}
    names {platform::identify platform::patterns}
    difference {`platform::identify` has no version of the C library in it on Linux.}
    example {platform::generic} ztcl-generic
    example {
        set tcl_platform(os) Linux
        set tcl_platform(machine) x86_64
        platform::generic
    } linux-x86_64
    example {
        set tcl_platform(os) Darwin
        set tcl_platform(machine) arm64
        platform::generic
    } macosx-arm
    example {
        set tcl_platform(os) {Windows NT}
        set tcl_platform(platform) windows
        set tcl_platform(machine) amd64
        platform::generic
    } win32-x86_64
    error {platform::generic x} {wrong # args: should be "platform::generic"} {TCL WRONGARGS}

    subcommand identify {
        synopsis platform::identify
        summary {Gives the identifier of the host, with the version of macOS on a Mac.}
        description {
            Gives the identifier OS-CPU of the host. On macOS the OS part names the version of the system from the major version of Darwin in `tcl_platform(osVersion)`, as in Tcl 9.1: Darwin 13 to 19 give `macosx10.9` to `macosx10.15`, Darwin 20 to 24 give `macos11` to `macos15`, and Darwin 25 and later give `macos26` and later. On the other systems it is the identifier of `platform::generic`.
        }
        returns {The identifier OS-CPU.}
        see {{platform::generic patterns}}
        example {platform::identify} ztcl-generic
        example {expr {[platform::identify] eq [platform::generic]}} 1
        example {
            set tcl_platform(os) Darwin
            set tcl_platform(machine) arm64
            set tcl_platform(osVersion) 25.0.0
            platform::identify
        } macos26-arm
        error {platform::identify x} {wrong # args: should be "platform::identify"} {TCL WRONGARGS}
    }

    subcommand patterns {
        synopsis {platform::patterns ID}
        summary {Gives the identifiers that a package built for an identifier can run on.}
        description {
            Gives a list that starts with ID. When the generic identifier of the host is not ID and ID starts with its OS part, the generic identifier comes next. The list ends with `tcl`, the identifier of a package of pure Tcl.

            An ID of a version of macOS, such as `macos26-arm`, gives each version down to `macos11` (macOS 26 comes after macOS 15), with the `x86_64` identifier after each `arm` one for Rosetta, then `macosx10.15-x86_64` to `macosx10.9-x86_64`. An ID such as `macosx10.12-x86_64` gives each version down to 10.9.

            ID can be any text: the command does not check its form.
        }
        returns {A list of identifiers that ends with `tcl`.}
        see {{platform::generic identify}}
        argument ID {
            type {platform identifier}
            summary {An identifier OS-CPU, such as one of `platform::identify`.}
        }
        example {platform::patterns [platform::identify]} {ztcl-generic tcl}
        example {platform::patterns macosx-arm} {macosx-arm tcl}
        example {platform::patterns macos12-arm} {macos12-arm macos12-x86_64 macos11-arm macos11-x86_64 macosx10.15-x86_64 macosx10.14-x86_64 macosx10.13-x86_64 macosx10.12-x86_64 macosx10.11-x86_64 macosx10.10-x86_64 macosx10.9-x86_64 tcl}
        example {
            set tcl_platform(os) Linux
            set tcl_platform(machine) x86_64
            platform::patterns linux-glibc2.3-x86_64
        } {linux-glibc2.3-x86_64 linux-x86_64 tcl}
        error {platform::patterns} {wrong # args: should be "platform::patterns id"} {TCL WRONGARGS}
    }
}
