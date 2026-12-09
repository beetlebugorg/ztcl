# Module `ztcl::template`

`ztcl::template` fills a text template with Tcl values. The tags follow Handlebars: `{{name}}` puts a value in the text with its HTML characters escaped, and blocks such as `{{#each}}` and `{{#if}}` repeat or choose parts of the text. A template parses one time to a tree, so the next renders cost only a walk of that tree in native code. `build` writes Tcl procs to a file ahead of time, for a program or a tclsh with no `ztcl::template`.

```tcl
package require ztcl::template
set page {
<ul>
  {{#each people}}
  <li>{{name}}, {{age}}</li>
  {{/each}}
</ul>
}
puts [ztcl::template render $page {people {{name Ann age 31} {name Bo age 7}}}]
```

The module is in the program, and it needs no capability: `package require ztcl::template` loads it. The parser and the code generator are Zig. A thin Tcl layer keeps the cache, the partials, and the files. A file of `build` runs in tclsh 8.6 and 9 too.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::template)

| Command | Description |
|---|---|
| [`ztcl::template render TEXT DATA`](https://beetlebug.org/ztcl/reference/ztcl-template/render/) | Gives the text of a template with the values of a dict. |
| [`ztcl::template eval TEXT ?DATA?`](https://beetlebug.org/ztcl/reference/ztcl-template/eval/) | Gives the text of a template with the variables of the caller. |
| [`ztcl::template compile TEXT`](https://beetlebug.org/ztcl/reference/ztcl-template/compile/) | Gives a command that renders a template. |
| [`ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? NAME TEXT ?NAME TEXT ...?` or `ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? FOLDER`](https://beetlebug.org/ztcl/reference/ztcl-template/build/) | Compiles templates ahead of time to a Tcl file of procs. |
| [`ztcl::template partial NAME TEXT`](https://beetlebug.org/ztcl/reference/ztcl-template/partial/) | Makes a template available as a partial. |
| [`ztcl::template helper NAME ?COMMAND?`](https://beetlebug.org/ztcl/reference/ztcl-template/helper/) | Adds, gives, or removes a helper. |

[//]: # (end commands)

```tcl
ztcl::template render TEXT DATA
ztcl::template eval TEXT ?DATA?
ztcl::template compile TEXT
ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? NAME TEXT ?NAME TEXT ...?
ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? FOLDER
ztcl::template partial NAME TEXT
ztcl::template helper NAME ?COMMAND?
```

| Command | Description |
|---|---|
| `render TEXT DATA` | Gives the text of the template with the values of the dict `DATA`. |
| `eval TEXT ?DATA?` | Same as `render`. With no `DATA`, the variables of the caller are the data, and an array is a dict. |
| `compile TEXT` | Gives a command that renders the template: `CMD DATA`. The same text gives the same command. |
| `build ?OPTION ...? NAME TEXT ...` | Gives the text of a Tcl file with a proc `NS::NAME DATA` for each template. With a `FOLDER`, each file `NAME.hbs` of the folder is a template. See [Build ahead of time](#build-ahead-of-time). |
| `partial NAME TEXT` | Makes the template `TEXT` available as `{{> NAME}}`. |
| `helper NAME ?COMMAND?` | Makes `COMMAND` available as `{{NAME ARG ...}}`. The command gets the values of the arguments, and a dict of the pairs `key=value` as a last argument when the call has some. With no `COMMAND`, gives the command. An empty `COMMAND` removes the helper. |

## Tags

| Tag | What it gives |
|---|---|
| `{{path}}` | The value, with `& < > " ' ` =` as HTML entities. |
| `{{{path}}}`, `{{& path}}` | The value, with no escapes. |
| `{{helper ARG ... key=ARG}}` | The result of a helper. An argument is a path, a string in quotes, a number, `true`, `false`, or a call in parentheses: `(eq a "x")`. |
| `{{#if X}} ... {{else if Y}} ... {{else}} ... {{/if}}` | The first part whose value is true. |
| `{{#unless X}} ... {{/unless}}`, `{{^X}} ... {{/X}}` | The part when the value is false. |
| `{{#each LIST}} ... {{else}} ... {{/each}}` | The part once for each element of a list, with the element as the context. The `else` part is for an empty list. |
| `{{#each LIST as \|item i\|}}` | The same, with names for the element and its index. |
| `{{#each pairs DICT as \|value key\|}}` | The part once for each key of a dict. `{{@key}}` is the key. |
| `{{#with X}} ... {{/with}}` | The part with `X` as the context, when `X` is true. |
| `{{> name}}`, `{{> name path}}` | A partial, with the context or with the value of `path`. |
| `{{! text}}`, `{{!-- text --}}` | A comment. The long form can contain `}}`. |
| `\{{` | The text `{{`. |

A path is the names of dict keys with dots between them: `a.b.c`. A number reads an element of a list: `items.0`. `this` is the context. `../` goes up one context, and `@root` is the data of `render`. In `#each`, `@index`, `@first`, `@last`, and `@key` give the place of the element.

A value is false when it is empty, `0`, or `false`. A missing key gives an empty string.

## White space

- A `~` next to the braces removes the white space on that side of the tag: `{{~x~}}`.
- A block tag, an `else`, a comment, or a partial that is alone on its line takes the whole line with it. So each block tag can be on its own line, and the output has no empty lines from the tags.

## Data

A Tcl value has no type: a dict and a list of an even length can be the same string. So the template says how it reads a value. A path step reads a key of a dict, or with a number, an element of a list. `#each` walks a list, and `#each pairs` walks a dict.

## Built-in helpers

`eq`, `ne`, `lt`, `gt`, `le`, and `ge` compare two values. `not`, `and`, and `or` combine values. `len` gives the length of a list, and `join LIST ?SEP?` joins it. `lookup DICT KEY` reads a key with a name from a value. `default X Y` gives `Y` when `X` is empty. `format FMT ARG ...` calls `format`, and `add A B` adds two numbers.

## Build ahead of time

`build` compiles templates to a Tcl file of plain procs. The program sources the file and calls the procs, with no parse of the templates at run time:

```tcl
package require ztcl::template
ztcl::template build -namespace ::page -o page.tcl \
    row {<li>{{name}}</li>} \
    list {<ul>{{#each people}}{{> row}}{{/each}}</ul>}

# In the program:
source page.tcl
puts [page::list {people {{name Ann} {name Bo}}}]
```

The body of each proc is straight Tcl: `append` of literal text, `dict exists` and `dict get` on local variables, `if`, `foreach`, and `string map` for the escapes. It has no `eval` of strings and no `uplevel`. `compile` makes the same code in memory, so `render` and a built file give the same text.

| Option | Description |
|---|---|
| `-namespace NS` | The namespace of the procs. The default is `::tpl`. |
| `-standalone` | Puts a copy of the runtime in the file. The file then runs with no `ztcl::template`, in ztcl and in tclsh 8.6 and 9. |
| `-o FILE` | Writes the file to `FILE` in place of the result. This needs the capabilities `file` and `channels`. |

- A partial `{{> NAME}}` is a call of the proc `NS::NAME` of the same file, or of a file with the same namespace.
- A helper is a call of the command of the helper. A file with no `-standalone` does a `package require ztcl::template::rt`, a small runtime. In a program with no `ztcl::template`, `ztcl::template::rt::helper NAME COMMAND` adds a helper.
- A name with no arguments, such as `{{now}}`, is a helper only when a helper of that name exists at the build or the compile. Add the helpers before the build.

`bench/stdlib/template/bench.tcl` measures one render of a page of 15 KB with each way.

## Errors

A template with a block that has no close, a close of the wrong block, an `else` outside a block, a tag with no end, or an unknown helper or partial gives an error with the code `ZTCL TEMPLATE`.

## Tests

`tests/template/cases.txt` has the cases. `tests/template/run.tcl` runs each case with `render`, with `compile`, and with a built file, in ztcl, and in tclsh 8.6 with the file of the package as its argument. With `-emit FILE`, it also writes a standalone file of all the cases, which checks itself in ztcl and in tclsh.
