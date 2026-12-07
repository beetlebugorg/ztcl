# The command reference: ztcl::template. The format is in
# docs/dev/reference-format.md.

command ztcl::template {
    area ztcl
    since 1.0.0-beta.12
    capability package
    flags {--allow package}
    setup {
        package require ztcl::template
    }
    synopsis {ztcl::template SUBCOMMAND ?ARG ...?}
    summary {Fills text templates in the style of Handlebars with Tcl values.}
    description {
        Fills a text template with the values of a dict. The tags follow Handlebars: `{{name}}` puts a value in the text with its HTML characters escaped, `{{{name}}}` puts it with no escapes, and the blocks `#if`, `#unless`, `#each`, and `#with` choose or repeat parts of the text. A template parses one time to a tree, and a native renderer walks the tree for each render. `build` writes Tcl procs to a file ahead of time, for a program with no ztcl::template.

        A path step reads a key of a dict, or with a number, an element of a list. `#each` walks a list, and `#each pairs` walks a dict, because a Tcl value has no type. A value is false when it is empty, `0`, or `false`. A block tag that is alone on its line takes the line with it.

        The module is Tcl code in the program. It needs the capability `package`.
    }
    returns {The result of the subcommand.}
    page modules/template/
    see {format subst string}
    example {ztcl::template render {Hi {{name}}!} {name Ann}} {Hi Ann!}
    error {ztcl::template nosuch} {unknown or ambiguous subcommand "nosuch": must be build, compile, eval, helper, partial, or render} {TCL LOOKUP SUBCOMMAND nosuch}

    subcommand render {
        synopsis {ztcl::template render TEXT DATA}
        summary {Gives the text of a template with the values of a dict.}
        description {Compiles TEXT, or takes the proc of an earlier compile of the same text, and runs it with DATA as the context.}
        returns {The text.}
        argument TEXT {
            type string
            summary {The template.}
        }
        argument DATA {
            type dict
            summary {The values.}
        }
        example {ztcl::template render {{{#each l}}{{@index}}:{{this}} {{/each}}} {l {a b}}} {0:a 1:b }
        example {ztcl::template render {{{a}} {{{a}}}} {a <b>}} {&lt;b&gt; <b>}
        example {ztcl::template render {{{#if x}}yes{{else}}no{{/if}}} {x 0}} no
        example {ztcl::template render {{{#each pairs d as |v k|}}{{k}}={{v}} {{/each}}} {d {x 1 y 2}}} {x=1 y=2 }
        error {ztcl::template render {{{#if x}}} {}} {the block if has no {{/if}}} {ZTCL TEMPLATE}
    }

    subcommand eval {
        synopsis {ztcl::template eval TEXT ?DATA?}
        summary {Gives the text of a template with the variables of the caller.}
        description {With DATA, the same as `render`. With no DATA, the variables of the caller are the data: a scalar is its value, and an array is a dict of its elements.}
        returns {The text.}
        argument TEXT {
            type string
            summary {The template.}
        }
        argument DATA {
            type dict
            optional
            summary {The values.}
        }
        example {set name Bo; ztcl::template eval {Hi {{name}}}} {Hi Bo}
        error {ztcl::template eval a b c} {wrong # args: should be "ztcl::template eval text ?data?"} {TCL WRONGARGS}
    }

    subcommand compile {
        synopsis {ztcl::template compile TEXT}
        summary {Gives a command that renders a template.}
        description {Compiles TEXT to a Tcl proc and gives its name. The command takes the data as its argument. The same text gives the same command.}
        returns {The name of the command.}
        argument TEXT {
            type string
            summary {The template.}
        }
        example {set t [ztcl::template compile {[{{x}}]}]; $t {x 1}} {[1]}
        error {ztcl::template compile {{{#if x}}{{/each}}}} {{{/each}} closes the block if} {ZTCL TEMPLATE}
    }

    subcommand build {
        synopsis {ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? NAME TEXT ?NAME TEXT ...?}
        synopsis {ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? FOLDER}
        summary {Compiles templates ahead of time to a Tcl file of procs.}
        flags {--allow package,file,channels}
        description {
            Compiles each template TEXT to a proc `NS::NAME` and gives the text of a Tcl file with these procs. The code of a proc is the code that `compile` makes: plain Tcl with `append`, `if`, `foreach`, and `dict get`, with no parse at run time and no `eval` of strings. A source of the file defines the procs, and `NS::NAME DATA` gives the text of the template.

            With FOLDER in place of the pairs, each file `NAME.hbs` of the folder is a template. A partial `{{> NAME}}` is a call of the proc `NS::NAME`. A helper is a call of the command of the helper, and a name with no arguments is a helper only when the helper exists at the build. The file does a `package require ztcl::template::rt` of the small runtime, and `ztcl::template::rt::helper NAME COMMAND` adds a helper in a program with no `ztcl::template`.
        }
        returns {The text of the file, or an empty string with `-o`.}
        argument NAME {
            type string
            summary {The name of the proc of the template.}
        }
        argument TEXT {
            type string
            summary {The template.}
        }
        argument FOLDER {
            type {folder name}
            summary {A folder with a file NAME.hbs for each template.}
        }
        option -namespace {
            value NS
            type {namespace name}
            default ::tpl
            summary {Sets the namespace of the procs.}
            description {The file makes the namespace NS, and each proc is `NS::NAME`. A partial is a call of a proc of the same namespace.}
            example {eval [ztcl::template build -namespace ::page hi {Hi {{name}}!}]; ::page::hi {name Ann}} {Hi Ann!}
            error {ztcl::template build -namespace} {wrong # args: should be "ztcl::template build ?-namespace ns? ?-standalone? ?-o file? name text ?name text ...?"} {TCL WRONGARGS}
        }
        option -standalone {
            type flag
            summary {Puts a copy of the runtime in the file.}
            description {With `-standalone`, the file has no `package require`. It runs in a program with no `ztcl::template`, and in tclsh 8.6 and 9.}
            example {eval [ztcl::template build -standalone -namespace ::s row {<td>{{this}}</td>} list {{{#each l}}{{> row}}{{/each}}}]; ::s::list {l {1 2}}} {<td>1</td><td>2</td>}
            noerrors {A flag has no value to check.}
        }
        option -o {
            value FILE
            type {file name}
            summary {Writes the file to FILE in place of the result.}
            description {With `-o`, the command needs the capabilities `file` and `channels`.}
            example {close [file tempfile f]; ztcl::template build -namespace ::o -o $f hi {Hi {{name}}!}; source $f; set r [::o::hi {name Cy}]; file delete $f; set r} {Hi Cy!}
            error {ztcl::template build -o} {wrong # args: should be "ztcl::template build ?-namespace ns? ?-standalone? ?-o file? name text ?name text ...?"} {TCL WRONGARGS}
        }
        example {eval [ztcl::template build -namespace ::b item {<li>{{name}}</li>}]; ::b::item {name Bo}} {<li>Bo</li>}
        error {ztcl::template build t {{{#if x}}}} {template "t": the block if has no {{/if}}} {ZTCL TEMPLATE}
        error {ztcl::template build -x a b} {bad option "-x": must be -namespace, -o, or -standalone} {ZTCL TEMPLATE}
    }

    subcommand partial {
        synopsis {ztcl::template partial NAME TEXT}
        summary {Makes a template available as a partial.}
        description {Compiles TEXT, and makes it available to each template as `{{> NAME}}`, which renders it with the context, or `{{> NAME path}}`, which renders it with the value of the path.}
        returns {An empty string.}
        argument NAME {
            type string
            summary {The name of the partial.}
        }
        argument TEXT {
            type string
            summary {The template.}
        }
        example {ztcl::template partial cell {<td>{{this}}</td>}; ztcl::template render {{{#each l}}{{> cell}}{{/each}}} {l {1 2}}} {<td>1</td><td>2</td>}
        error {ztcl::template render {{{> nosuch}}} {}} {no partial "nosuch"} {ZTCL TEMPLATE}
    }

    subcommand helper {
        synopsis {ztcl::template helper NAME ?COMMAND?}
        summary {Adds, gives, or removes a helper.}
        description {Makes COMMAND available as `{{NAME ARG ...}}` and in a call in parentheses. The command gets the values of the arguments, and a dict of the pairs `key=value` as a last argument when the call has some. With no COMMAND, gives the command of the helper. An empty COMMAND removes the helper. The built-in helpers are eq, ne, lt, gt, le, ge, not, and, or, len, join, lookup, default, format, and add.}
        returns {The command, or an empty string.}
        argument NAME {
            type string
            summary {The name of the helper.}
        }
        argument COMMAND {
            type {command prefix}
            optional
            summary {The command.}
        }
        example {ztcl::template helper up {string toupper}; ztcl::template render {{{up name}}} {name ann}} ANN
        error {ztcl::template helper nosuch} {no helper "nosuch"} {ZTCL TEMPLATE}
    }
}
