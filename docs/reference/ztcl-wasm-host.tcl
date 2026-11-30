# The command reference: ztcl::wasm::host. The format is in
# docs/dev/reference-format.md.

command ztcl::wasm::host {
    area ztcl
    since 1.0.0-beta.4
    flags {--allow vm}
    setup {
        package require ztcl::wasm::host
        # (import "vm" "last_error" (func (param i32 i32) (result i32))), (import "vm" "start" (func (param i32) (result i32))), (memory (export "memory") 1), and an export of each import
        set m [ztcl::wasm new [binary decode hex 0061736d01000000010c0260027f7f017f60017f017f021c0202766d0a6c6173745f6572726f72000002766d05737461727400010503010001071f03066d656d6f727902000a6c6173745f6572726f7200000573746172740001]]
    }
    synopsis {ztcl::wasm::host SUBCOMMAND ?ARG ...?}
    summary {Gives a WebAssembly module the import families of ztcl features, such as the Linux guests of ztcl::vm.}
    description {
        A family is a set of imports with one wasm module name, for one feature of ztcl. The family `vm` gives a module the guests of `ztcl::vm`: `create`, `start`, `exec`, `exit_code`, `output`, `status`, `stop`, `delete`, `snapshot`, `restore`, and `last_error`. `wit/host/vm.wit` defines it.

        Load the module with `package require ztcl::wasm::host`. A module gets a family only through the option `-grant` of `instantiate`, and a grant needs the capability of the feature, so a module never gets more than its host. Each import gives an `i32`: a result of 0 or more, or a negative error code, with the text in `last_error`. Each call checks each byte range against the memory of the module. Each import is a Tcl proc, so its calls use compute units of the interpreter.

        The examples of this page run with `--allow vm`, and the setup makes the module `$m`, which imports `vm.last_error` and `vm.start` and exports them again.
    }
    returns {The result of the subcommand.}
    page modules/wasm-host/
    see {ztcl::wasm}
    example {ztcl::wasm::host families} {vm info location motion audio}
    error {ztcl::wasm::host bogus} {unknown subcommand "bogus": must be delete, families, or instantiate} {TCL LOOKUP INDEX subcommand}
    error {ztcl::wasm::host} {wrong # args: should be "ztcl::wasm::host delete|families|instantiate ?arg ...?"} {TCL WRONGARGS}

    subcommand instantiate {
        synopsis {ztcl::wasm::host instantiate MODULE ?-grant DICT? ?OPTION VALUE ...?}
        summary {Instantiates a module with the import families of a grant, and gives an instance handle.}
        description {Calls `ztcl::wasm instantiate` with the imports of each family of `-grant` and the other options. A family is the wasm module name of its imports, and a module name of `-imports` that is a family of the grant is an error. A failed instantiation frees what the grant made.}
        returns {An instance handle.}
        see {{ztcl::wasm instantiate} {ztcl::wasm::host delete}}
        argument MODULE {
            type handle
            summary {A module handle from `ztcl::wasm new` or `load`.}
        }
        example {
            set w [ztcl::wasm::host instantiate $m -grant {vm {}}]
            ztcl::wasm call $w start 9
        } -2
        example {
            ztcl::wasm call $w last_error 0 100
            ztcl::wasm memory $w string 0 26
        } {no guest with the handle 9}
        error {ztcl::wasm::host instantiate $m} {missing import "vm" "last_error"} {ZTCL WASM LINK}
        error {ztcl::wasm::host instantiate $m -grant {tk {}}} {no import family "tk": must be vm, info, location, motion, audio} {ZTCL WASM GRANT tk}
        error {ztcl::wasm::host instantiate} {wrong # args: should be "ztcl::wasm::host instantiate module ?-grant dict? ?option value ...?"} {TCL WRONGARGS}
        option -grant {
            value DICT
            type dict
            summary {Gives the module the families of the dict: each name with a dict of its options.}
            description {The family `vm` needs the capability `vm`. Its options: `-options LIST`, the options of `ztcl::vm create` that the module can give (by default `-image -cpus -memory -cmdline -entropy -balloon -warm`); `-fixed LIST`, the options that the host gives to each guest; `-guests N`, the most guests at one time (4); `-timeout MS`, the time limit of `exec` with no output (30,000); `-snapshots DIR`, the folder of `snapshot` and `restore` (none); and `-max-bytes N`, the most bytes of an input (67,108,864).}
            example {
                set g [ztcl::wasm::host instantiate $m -grant {vm {-guests 1 -timeout 5000}}]
                ztcl::wasm call $g start 1
            } -2
            error {ztcl::wasm::host instantiate $m -grant {vm {-bogus 1}}} {bad option "-bogus" of the family vm: must be -fixed, -guests, -max-bytes, -options, -snapshots, or -timeout} {ZTCL WASM GRANT vm}
            error {ztcl::wasm::host instantiate $m -grant {vm {-guests 0}}} {the value of -guests must be an integer above 0: "0"} {ZTCL WASM GRANT vm}
            error {ztcl::wasm::host instantiate $m -grant {vm {}} -imports {vm {}}} {the module name "vm" is in -imports and in -grant} {ZTCL WASM GRANT vm}
        }
    }

    subcommand delete {
        synopsis {ztcl::wasm::host delete ?INSTANCE ...?}
        summary {Frees what each family made for the instances, and deletes them.}
        description {For each instance, deletes each guest that the module made with the family `vm`, then deletes the instance with `ztcl::wasm delete`. An instance of `ztcl::wasm instantiate` has no families, and the command only deletes it.}
        returns {An empty string.}
        see {{ztcl::wasm delete}}
        example {
            set d [ztcl::wasm::host instantiate $m -grant {vm {}}]
            ztcl::wasm::host delete $d
        } {}
        example {
            set d [ztcl::wasm::host instantiate $m -grant {vm {}}]
            ztcl::wasm::host delete $d
            catch {ztcl::wasm call $d start 1} msg opts
            list [string match {can not find wasm instance*} $msg] [dict get $opts -errorcode]
        } {1 {ZTCL WASM HANDLE}}
        error {ztcl::wasm::host delete bogus} {can not find wasm instance "bogus"} {ZTCL WASM HANDLE}
    }

    subcommand families {
        synopsis {ztcl::wasm::host families}
        summary {Gives the names of the import families of the build.}
        description {The names of the families that `-grant` of `instantiate` can give. This version has the family `vm`.}
        returns {A list of names.}
        example {ztcl::wasm::host families} {vm info location motion audio}
        error {ztcl::wasm::host families x} {wrong # args: should be "ztcl::wasm::host families"} {TCL WRONGARGS}
    }
}
