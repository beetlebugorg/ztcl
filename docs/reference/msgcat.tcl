# The command reference: msgcat. The format is in
# docs/dev/reference-format.md.

command msgcat {
    area system
    since 1.0.0-beta.1
    capability clock
    flags {--allow clock}
    synopsis {msgcat::mc SRC ?ARG ...?}
    synopsis {msgcat::COMMAND ?ARG ...?}
    summary {Message catalogs for text in more than one language, as the msgcat package 1.6.1 of Tcl.}
    description {
        Message catalogs for text in more than one language, as the msgcat package 1.6.1 of Tcl. Each namespace is a package with its own messages and options. `mcset` adds a translation for a locale, `mclocale` sets the locale, and `mc` gives the text for the current locale and the namespace of the caller or one of its parents, with `format` on the arguments, or calls `mcunknown`. `mcload` sources the `.msg` file of each loaded locale of a folder, `mcpreferences` gives the locale and its parents, `mcexists` tests for a translation, and `mcmax` gives the longest translation. `mcpackagelocale` gives a namespace its own locale, `mcpackageconfig` sets its folder and its callbacks, `mcloadedlocales` lists or clears the loaded locales, and `mcforgetpackage` removes the data of a namespace.

        Each subcommand of this page is a command of the namespace `msgcat`: the page `msgcat mcset` is the command `msgcat::mcset`. The commands exist only with the capability `clock`, since the formats of `clock` keep their names of months and days in the catalog of the namespace `::tcl::clock`. With the capability `package` too, `package require msgcat` gives 1.6.1. `mcload` and the folder of `mcpackageconfig` also need the capabilities `file` and `channels`.

        A locale is a name such as `fr` or `fr_CA`, in lowercase after `mclocale`. A locale has parents: `fr_ca` has the parent `fr`, and the last parent of each locale is the root locale, the empty string. A lookup tries the current locale, then each parent, in each namespace from the namespace of the caller up to the global namespace.

        The locale at the start is `c`. It does not come from the environment of the host, so a script sees the same locale on each host.
    }
    returns {The result of the command.}
    names {msgcat::mc msgcat::mclocale msgcat::mcmset msgcat::mcset msgcat::mcexists msgcat::mcload msgcat::mcmax msgcat::mcpreferences msgcat::mcflset msgcat::mcflmset msgcat::mcunknown msgcat::mcloadedlocales msgcat::mcpackagelocale msgcat::mcpackageconfig msgcat::mcforgetpackage msgcat::mcn msgcat::mcutil msgcat::mcpackagenamespaceget}
    see {{clock format} format namespace}
    difference {The locale at the start is `c`. Tcl reads it from the environment variables `LC_ALL`, `LC_MESSAGES`, and `LANG`, and on Windows from the registry.}
    example {msgcat::mclocale fr; msgcat::mcset fr Hello Bonjour; msgcat::mc Hello} Bonjour
    example {msgcat::mcset fr "%d files" "%d fichiers"; msgcat::mc "%d files" 3} {3 fichiers}
    example {namespace eval app { msgcat::mcset fr Bye Salut; msgcat::mc Bye }} Salut
    example {namespace eval other { msgcat::mc Bye }} Bye -note {The translation of app is not in the catalog of other.}
    error {msgcat::mc} {wrong # args: should be "msgcat::mc src ?arg ...?"} {TCL WRONGARGS}

    subcommand mc {
        synopsis {msgcat::mc SRC ?ARG ...?}
        summary {Gives the translation of a text for the current locale.}
        description {
            Looks up SRC in the catalog of the namespace of the caller for each locale of `mcpreferences`, in order, and then in the parent namespaces up to the global namespace. The first translation is the result. With one ARG or more, the result goes through `format` with the ARGs.

            With no translation, `mc` calls the unknown command of the namespace (`mcpackageconfig set unknowncmd`), or `mcunknown`, which gives SRC through `format` with the ARGs.
        }
        returns {The translation, or SRC when the catalog has none.}
        see {{msgcat mcset} {msgcat mcunknown} format}
        argument SRC {
            type string
            summary {The text to translate, also the key of the catalog.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {A value for a `%` field of the translation.}
        }
        example {msgcat::mclocale fr; msgcat::mcset fr Hello Bonjour; msgcat::mc Hello} Bonjour
        example {msgcat::mc Nope} Nope -note {No translation: the result is the text.}
        example {msgcat::mclocale fr_ca; msgcat::mc Hello} Bonjour -note {fr is a parent of fr_ca.}
        example {namespace eval app::ui { msgcat::mc Hello }} Bonjour -note {The global namespace is a parent of each namespace.}
        example {msgcat::mcset fr "%s apples" "%s pommes"; msgcat::mc "%s apples" 3} {3 pommes}
        error {msgcat::mc} {wrong # args: should be "msgcat::mc src ?arg ...?"} {TCL WRONGARGS}
        error {msgcat::mc "%d items" x} {expected integer but got "x"} {TCL VALUE NUMBER} -note {The error of format.}
    }

    subcommand mclocale {
        synopsis {msgcat::mclocale ?LOCALE?}
        summary {Gives the current locale, or sets it.}
        description {
            With no LOCALE, gives the current locale. With LOCALE, sets the current locale to LOCALE in lowercase and gives it. A new locale loads each new locale of its preferences for each namespace with a `mcfolder` or a `loadcmd`, and then calls the `changecmd` of each namespace that has one. A namespace with a locale of its own from `mcpackagelocale` does not change.

            A LOCALE with the characters of a path, such as `../x`, is an error, since `mcload` makes a file name of it. An empty LOCALE is the root locale.
        }
        returns {The current locale.}
        see {{msgcat mcpreferences} {msgcat mcpackagelocale}}
        argument LOCALE {
            type {locale name}
            optional
            summary {The new locale, such as `fr` or `en_US`.}
        }
        example {msgcat::mclocale} c
        example {msgcat::mclocale fr_CA} fr_ca
        example {msgcat::mclocale ""} {}
        error {msgcat::mclocale a b} {wrong # args: should be "mclocale ?newLocale?"} NONE
        error {msgcat::mclocale ../x} {invalid newLocale value "../x": could be path to unsafe code.} NONE
    }

    subcommand mcpreferences {
        synopsis {msgcat::mcpreferences}
        summary {Gives the current locale and its parents, in the order of a lookup.}
        description {Gives the list of locales that `mc` tries: the current locale, each parent that the removal of the last `_` part makes, and the root locale, the empty string.}
        returns {A list of locales that ends with the empty string.}
        see {{msgcat mclocale} {msgcat mc}}
        example {msgcat::mcpreferences} {c {}}
        example {msgcat::mclocale fr_CA; msgcat::mcpreferences} {fr_ca fr {}}
        example {msgcat::mclocale en_US_posix; msgcat::mcpreferences} {en_us_posix en_us en {}}
        error {msgcat::mcpreferences x} {wrong # args: should be "msgcat::mcpreferences"} {TCL WRONGARGS} -tcl 8.6
        example {msgcat::mcpreferences x} x -tcl 9.1 -note {In Tcl 9.1 the words set the list of preferences.}
    }

    subcommand mcset {
        synopsis {msgcat::mcset LOCALE SRC ?TRANSLATION?}
        summary {Adds a translation of one text for a locale.}
        description {Sets the translation of SRC for LOCALE in the catalog of the namespace of the caller. With no TRANSLATION, the translation is SRC. A second `mcset` of the same SRC and LOCALE replaces the first.}
        returns {The translation.}
        see {{msgcat mcmset} {msgcat mcflset} {msgcat mc}}
        argument LOCALE {
            type {locale name}
            summary {The locale of the translation.}
        }
        argument SRC {
            type string
            summary {The text to translate.}
        }
        argument TRANSLATION {
            type string
            optional
            default SRC
            summary {The text for LOCALE.}
        }
        example {msgcat::mcset fr Hello Bonjour} Bonjour
        example {msgcat::mcset de Hi} Hi
        example {msgcat::mcset fr Yes Oui; msgcat::mclocale fr; msgcat::mc Yes} Oui
        error {msgcat::mcset fr} {wrong # args: should be "msgcat::mcset locale src ?dest?"} {TCL WRONGARGS}
    }

    subcommand mcmset {
        synopsis {msgcat::mcmset LOCALE PAIRS}
        summary {Adds the translations of a list of texts for a locale.}
        description {Sets a translation for each pair of a text and its translation in PAIRS, as `mcset` does for one. An empty PAIRS adds no translation.}
        returns {The count of translations.}
        see {{msgcat mcset} {msgcat mcflmset}}
        argument LOCALE {
            type {locale name}
            summary {The locale of the translations.}
        }
        argument PAIRS {
            type {list of texts and translations}
            summary {Each text followed by its translation.}
        }
        example {msgcat::mcmset fr {a A b B}} 2
        example {msgcat::mcmset fr {a A b B}; msgcat::mclocale fr; msgcat::mc b} B
        example {msgcat::mcmset fr {}} 0
        error {msgcat::mcmset fr {a A b}} {bad translation list: should be "msgcat::mcmset locale {src dest ...}"} NONE
        error {msgcat::mcmset} {wrong # args: should be "msgcat::mcmset locale pairs"} {TCL WRONGARGS}
    }

    subcommand mcflset {
        synopsis {msgcat::mcflset SRC ?TRANSLATION?}
        summary {Adds a translation for the locale of the file that mcload reads.}
        description {
            In a `.msg` file that `mcload` reads, sets the translation of SRC for the locale of the file, as `mcset` does. A file `fr.msg` sets the translations of `fr`.

            Outside a file of `mcload`, the locale is the root locale, the empty string, so the translation is the one of each locale with no translation of its own.
        }
        returns {The translation.}
        see {{msgcat mcload} {msgcat mcset}}
        argument SRC {
            type string
            summary {The text to translate.}
        }
        argument TRANSLATION {
            type string
            optional
            default SRC
            summary {The text for the locale of the file.}
        }
        example {msgcat::mcflset Hello Bonjour} Bonjour
        example {msgcat::mclocale de; msgcat::mcflset A B; msgcat::mc A} B -note {Outside mcload, the locale is the root locale.}
        error {msgcat::mcflset} {wrong # args: should be "msgcat::mcflset src ?dest?"} {TCL WRONGARGS}
    }

    subcommand mcflmset {
        synopsis {msgcat::mcflmset PAIRS}
        summary {Adds a list of translations for the locale of the file that mcload reads.}
        description {In a `.msg` file of `mcload`, sets a translation for each pair of a text and its translation in PAIRS, for the locale of the file. Outside such a file, the locale is the root locale.}
        returns {The count of translations.}
        see {{msgcat mcload} {msgcat mcmset}}
        argument PAIRS {
            type {list of texts and translations}
            summary {Each text followed by its translation.}
        }
        example {msgcat::mcflmset {a b}} 1
        example {msgcat::mcflmset {}} 0
        error {msgcat::mcflmset} {wrong # args: should be "msgcat::mcflmset pairs"} {TCL WRONGARGS}
    }

    subcommand mcload {
        synopsis {msgcat::mcload FOLDER}
        summary {Sources the message file of each loaded locale from a folder.}
        description {
            For each locale of `mcloadedlocales loaded`, sources the file `LOCALE.msg` of FOLDER when it exists, with `ROOT.msg` for the root locale. The file runs in the namespace of the caller, and its `mcflset` and `mcflmset` commands set the translations of its locale. A missing file or a missing FOLDER is no error.

            The command needs the capabilities `file` and `channels`: with no `file`, the call is the error `invalid command name "file"`. In the sandbox the folder is a path below the root folder of the interpreter.
        }
        returns {The count of files that it sourced.}
        see {{msgcat mcflset} {msgcat mcpackageconfig} source}
        flags {--allow file,channels}
        argument FOLDER {
            type {folder path}
            summary {The folder of the `.msg` files.}
        }
        example {
            file mkdir msgs
            set f [open msgs/fr.msg w]
            puts $f {msgcat::mcflset Bye Salut}
            close $f
            msgcat::mclocale fr
            list [msgcat::mcload msgs] [msgcat::mc Bye]
        } {1 Salut}
        example {msgcat::mcload nosuch} 0
        error {msgcat::mcload} {wrong # args: should be "msgcat::mcload dir"} {TCL WRONGARGS}
    }

    subcommand mcexists {
        synopsis {msgcat::mcexists ?-exactnamespace? ?-exactlocale? SRC}
        summary {Tests whether a text has a translation.}
        description {Gives 1 when `mc` finds a translation of SRC, and 0 when it does not. It calls no unknown command. The options limit the search to the namespace of the caller or to the current locale.}
        returns {1 or 0.}
        see {{msgcat mc}}
        argument SRC {
            type string
            summary {The text to look up.}
        }
        example {msgcat::mclocale fr; msgcat::mcset fr Hello Bonjour; msgcat::mcexists Hello} 1
        example {msgcat::mcexists Zip} 0
        error {msgcat::mcexists} {wrong # args: should be "msgcat::mcexists ?-exactnamespace? ?-exactlocale? src"} NONE -tcl 8.6
        error msgcat::mcexists {wrong # args: should be "msgcat::mcexists ?-exactnamespace? ?-exactlocale? ?-namespace ns? src"} NONE -tcl 9.1
        option -exactnamespace {
            type flag
            summary {Looks only in the namespace of the caller, and not in its parents.}
            description {With the option, a translation of a parent namespace does not count.}
            example {msgcat::mclocale fr; msgcat::mcset fr X Y; namespace eval z { list [msgcat::mcexists X] [msgcat::mcexists -exactnamespace X] }} {1 0}
            error {msgcat::mcexists -bogus X} {unknown option "-bogus"} NONE
        }
        option -exactlocale {
            type flag
            summary {Looks only in the current locale, and not in its parents.}
            description {With the option, a translation of a parent locale, such as `fr` for `fr_ca`, does not count.}
            example {msgcat::mclocale fr_ca; msgcat::mcset fr X Y; list [msgcat::mcexists X] [msgcat::mcexists -exactlocale X]} {1 0}
            error {msgcat::mcexists a b} {wrong # args: should be "msgcat::mcexists ?-exactnamespace? ?-exactlocale? src"} NONE -note {Each word before SRC must be an option.} -tcl 8.6
            error {msgcat::mcexists a b} {wrong # args: should be "msgcat::mcexists ?-exactnamespace? ?-exactlocale? ?-namespace ns? src"} NONE -note {Each word before SRC must be an option.} -tcl 9.1
        }
    }

    subcommand mcmax {
        synopsis {msgcat::mcmax ?SRC ...?}
        summary {Gives the length of the longest translation of a list of texts.}
        description {Gives the largest `string length` of the result of `mc` for each SRC. A text with no translation counts with its own length. With no SRC, the result is 0. A script can use it to make a column of text as wide as its longest label.}
        returns {A non-negative integer.}
        see {{msgcat mc} {string length}}
        argument SRC {
            type string
            optional
            repeats
            summary {A text to translate and measure.}
        }
        example {msgcat::mclocale fr; msgcat::mcset fr Long abcdefgh; msgcat::mcmax X Long Zz} 8
        example {msgcat::mcmax abc} 3
        example {msgcat::mcmax} 0
        noerrors {Each count of texts is valid, and a text with no translation counts with its own length.}
    }

    subcommand mcunknown {
        synopsis {msgcat::mcunknown LOCALE SRC ?ARG ...?}
        summary {Gives the result of mc for a text with no translation.}
        description {
            `mc` calls it with the current locale, SRC, and the ARGs of `mc` when no catalog has a translation. The command of the package gives SRC, through `format` with the ARGs when there is one.

            A script can define its own `msgcat::mcunknown` with `proc`, for example to mark the texts that need a translation. A namespace can have its own command with `mcpackageconfig set unknowncmd`.
        }
        returns {The text that `mc` gives.}
        see {{msgcat mc} {msgcat mcpackageconfig}}
        argument LOCALE {
            type {locale name}
            summary {The current locale.}
        }
        argument SRC {
            type string
            summary {The text with no translation.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {A value for a `%` field of SRC.}
        }
        example {msgcat::mcunknown fr Hello} Hello
        example {msgcat::mcunknown fr "%s x" 5} {5 x}
        example {proc msgcat::mcunknown {locale src args} { return "?$src?" }; msgcat::mc Hello} ?Hello?
        error {msgcat::mcunknown} {wrong # args: should be "msgcat::mcunknown locale src ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand mcloadedlocales {
        synopsis {msgcat::mcloadedlocales loaded}
        synopsis {msgcat::mcloadedlocales clear}
        summary {Lists the loaded locales, or forgets the ones that are not in use.}
        description {
            The loaded locales are the locales whose files `mcload` reads: the locales of `mcpreferences`, and each locale of an earlier `mclocale` or `mcpackagelocale`.

            `loaded` gives the list. `clear` removes each loaded locale that is not in `mcpreferences` or in the preferences of a package, with its translations.
        }
        returns {The list of loaded locales for `loaded`, and an empty string for `clear`.}
        see {{msgcat mcload} {msgcat mcpackagelocale}}
        argument SUBCOMMAND {
            type word
            values {clear loaded}
            choice loaded {Gives the list of the loaded locales.}
            choice clear {Removes the locales that are not in use.}
            summary {What to do.}
        }
        example {msgcat::mclocale fr; msgcat::mcloadedlocales loaded} {c {} fr}
        example {msgcat::mcloadedlocales clear; msgcat::mcloadedlocales loaded} {{} fr}
        error {msgcat::mcloadedlocales bogus} {unknown subcommand "bogus": must be clear, or loaded} NONE
        error {msgcat::mcloadedlocales} {wrong # args: should be "mcloadedlocales subcommand"} NONE
    }

    subcommand mcpackagelocale {
        synopsis {msgcat::mcpackagelocale set ?LOCALE?}
        synopsis {msgcat::mcpackagelocale get|preferences|loaded|isset|unset|clear}
        synopsis {msgcat::mcpackagelocale present LOCALE}
        summary {Gives the namespace of the caller a locale of its own.}
        description {
            A namespace with a locale of its own looks up its texts in that locale, and the other namespaces use the locale of `mclocale`. Each word is a subcommand:

            - `set ?LOCALE?` gives the namespace the locale LOCALE, or the current locale with no LOCALE, and gives it.
            - `get` gives the locale of the namespace, or the locale of `mclocale` when it has none.
            - `preferences` gives the locale of the namespace and its parents, as `mcpreferences` does.
            - `loaded` gives the loaded locales of the namespace.
            - `isset` gives 1 when the namespace has a locale of its own.
            - `unset` removes the locale of the namespace.
            - `present LOCALE` gives 1 when LOCALE is a loaded locale of the namespace.
            - `clear` forgets the loaded locales that the namespace does not use.
        }
        returns {The locale for `set` and `get`, a list for `preferences` and `loaded`, 1 or 0 for `isset` and `present`, and an empty string for `unset` and `clear`.}
        see {{msgcat mclocale} {msgcat mcpackageconfig}}
        argument SUBCOMMAND {
            type word
            values {clear get isset loaded present preferences set unset}
            summary {What to do.}
        }
        argument LOCALE {
            type {locale name}
            optional
            summary {The locale of `set` and `present`.}
        }
        example {namespace eval p3 { msgcat::mcpackagelocale get }} c -note {With no locale of its own, the locale of mclocale.}
        example {namespace eval p1 { msgcat::mcpackagelocale set de; msgcat::mcpackagelocale get }} de
        example {namespace eval p1 { msgcat::mcpackagelocale preferences }} {de {}}
        example {list [namespace eval p1 { msgcat::mcpackagelocale isset }] [namespace eval p2 { msgcat::mcpackagelocale isset }]} {1 0}
        example {namespace eval p1 { msgcat::mcpackagelocale present de }} 1
        example {namespace eval p1 { msgcat::mcpackagelocale unset; msgcat::mcpackagelocale isset }} 0
        error {msgcat::mcpackagelocale bogus} {unknown subcommand "bogus": must be clear, get, isset, loaded, present, set, or unset} NONE
        error {msgcat::mcpackagelocale} {wrong # args: should be "mcpackagelocale subcommand ?locale?"} NONE -tcl 8.6
        error msgcat::mcpackagelocale {wrong # args: should be "msgcat::mcpackagelocale subcommand ?arg ...?"} {TCL WRONGARGS} -tcl 9.1
        error {msgcat::mcpackagelocale present} {wrong # args: should be "mcpackagelocale present locale"} NONE -tcl 8.6
        error {msgcat::mcpackagelocale present} {wrong # args: should be "msgcat::mcpackagelocale present locale"} NONE -tcl 9.1
    }

    subcommand mcpackageconfig {
        synopsis {msgcat::mcpackageconfig get|isset|unset OPTION}
        synopsis {msgcat::mcpackageconfig set OPTION VALUE}
        summary {Reads or sets an option of the package of the namespace of the caller.}
        description {
            Each namespace has these options:

            - `mcfolder`: the folder of its `.msg` files. `set` runs `mcload` on the folder at once, and the folder is loaded again for each new locale. It needs the capabilities `file` and `channels`.
            - `loadcmd`: a command that gets the new locales as arguments, for a package that loads its own catalogs. `set` calls it at once with the loaded locales.
            - `changecmd`: a command that gets the new locale and its parents after each `mclocale` with a new locale.
            - `unknowncmd`: the command that `mc` calls in place of `mcunknown` for a text of the namespace with no translation. An empty value is `mcunknown`.

            `get` gives the value, `isset` gives 1 when the option has a value, `unset` removes the value, and `set` sets it.
        }
        returns {The value for `get`, 1 or 0 for `isset`, the count of files that `mcload` read for `set mcfolder`, and 0 for `set` of each other option.}
        see {{msgcat mcload} {msgcat mcunknown} {msgcat mcpackagelocale}}
        argument SUBCOMMAND {
            type word
            values {get isset set unset}
            summary {What to do.}
        }
        argument OPTION {
            type word
            values {mcfolder loadcmd changecmd unknowncmd}
            summary {The name of the option.}
        }
        argument VALUE {
            type {path or command prefix}
            optional
            summary {The new value, for `set`.}
        }
        example {namespace eval p4 { proc u {l s args} {return U:$s}; msgcat::mcpackageconfig set unknowncmd [namespace current]::u; msgcat::mc nope }} U:nope
        example {namespace eval p4 { msgcat::mcpackageconfig isset unknowncmd }} 1
        example {namespace eval p4 { msgcat::mcpackageconfig get unknowncmd }} ::p4::u
        example {namespace eval p4 { msgcat::mcpackageconfig unset unknowncmd; msgcat::mcpackageconfig isset unknowncmd }} 0
        example {
            namespace eval q {
                msgcat::mcpackageconfig set changecmd [list apply {{args} {puts "new: $args"}}]
            }
            msgcat::mclocale de
        } de -output "new: de {}\n"
        error {namespace eval p5 { msgcat::mcpackageconfig get mcfolder }} {package option "mcfolder" not set} NONE
        error {msgcat::mcpackageconfig set bogus 1} {bad option "bogus": must be mcfolder, loadcmd, changecmd, or unknowncmd} NONE
        error {msgcat::mcpackageconfig bogus mcfolder} {unknown subcommand "bogus": must be get, isset, set, or unset} NONE
        error {msgcat::mcpackageconfig get} {wrong # args: should be "mcpackageconfig subcommand option ?value?"} NONE
    }

    subcommand mcforgetpackage {
        synopsis {msgcat::mcforgetpackage}
        summary {Removes the translations and the options of the namespace of the caller.}
        description {Removes each translation, the locale of `mcpackagelocale`, and each option of `mcpackageconfig` of the namespace of the caller. The translations of the other namespaces stay.}
        returns {An empty string.}
        see {{msgcat mcpackageconfig} {msgcat mcpackagelocale}}
        example {namespace eval p3 { msgcat::mcset fr X Y; msgcat::mcforgetpackage; msgcat::mcexists -exactnamespace X }} 0
        example {msgcat::mcforgetpackage} {}
        error {msgcat::mcforgetpackage x} {wrong # args: should be "msgcat::mcforgetpackage"} {TCL WRONGARGS}
    }

    subcommand mcn {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {msgcat::mcn NS SRC ?ARG ...?}
        summary {Gives the translation of a text in the catalog of a namespace.}
        description {Does what `mc` does, but looks up SRC in the catalog of the namespace NS and its parents, in place of the namespace of the caller.}
        returns {The translation, or SRC when the catalog has none.}
        see {{msgcat mc} {msgcat mcset}}
        argument NS {
            type {namespace name}
            summary {The namespace of the catalog.}
        }
        argument SRC {
            type string
            summary {The text to translate.}
        }
        argument ARG {
            type string
            repeats
            summary {The values for `format`.}
        }
        example {namespace eval q { msgcat::mcset fr K V }; msgcat::mclocale fr; msgcat::mcn ::q K} V
        example {msgcat::mcn :: x} x
        error {msgcat::mcn} {wrong # args: should be "msgcat::mcn ns src ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand mcutil {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {msgcat::mcutil getpreferences LOCALE}
        synopsis {msgcat::mcutil getsystemlocale}
        summary {Gives the preferences of a locale, or the locale of the system.}
        description {`getpreferences` gives the list of locales that `mc` tries for LOCALE, as `mcpreferences` does for the current locale. `getsystemlocale` gives the locale of the environment: `LC_ALL`, `LC_MESSAGES`, or `LANG`, in that order.}
        returns {A list of locales, or a locale.}
        see {{msgcat mcpreferences} {msgcat mclocale}}
        example {msgcat::mcutil getpreferences fr_CA} {fr_ca fr {}}
        error {msgcat::mcutil} {wrong # args: should be "msgcat::mcutil subcommand ?arg ...?"} {TCL WRONGARGS}
        error {msgcat::mcutil bogus} {unknown subcommand "bogus": must be getpreferences, or getsystemlocale} {TCL LOOKUP SUBCOMMAND bogus}
        error {msgcat::mcutil getsystemlocale x} {wrong # args: should be "msgcat::mcutil getsystemlocale"} {TCL WRONGARGS}
    }

    subcommand mcpackagenamespaceget {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {msgcat::mcpackagenamespaceget}
        summary {Gives the namespace whose catalog the caller uses.}
        description {Gives the namespace of the caller, as the commands of msgcat find it. A package can call it to know its own catalog.}
        returns {A namespace name.}
        see {{msgcat mcn} {msgcat mcpackagelocale}}
        example {msgcat::mcpackagenamespaceget} ::
        example {namespace eval a { msgcat::mcpackagenamespaceget }} ::a
        error {msgcat::mcpackagenamespaceget x} {wrong # args: should be "msgcat::mcpackagenamespaceget"} {TCL WRONGARGS}
    }
}
