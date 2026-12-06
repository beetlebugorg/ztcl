# Module `ztcl::template`

`ztcl::template` fills a text template with Tcl values. The tags follow Handlebars: `{{name}}` puts a value in the text with its HTML characters escaped, and blocks such as `{{#each}}` and `{{#if}}` repeat or choose parts of the text. A template compiles one time to a Tcl proc, so the next renders cost only the run of that proc.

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

The module is Tcl code in the program, and it needs the capability `package`. It also runs in tclsh 8.6 and 9 when a script sources `src/lib/template.tcl`.

## Commands

```tcl
ztcl::template render TEXT DATA
ztcl::template eval TEXT ?DATA?
ztcl::template compile TEXT
ztcl::template partial NAME TEXT
ztcl::template helper NAME ?COMMAND?
```

| Command | What it does |
|---|---|
| `render TEXT DATA` | Gives the text of the template with the values of the dict `DATA`. |
| `eval TEXT ?DATA?` | Same as `render`. With no `DATA`, the variables of the caller are the data, and an array is a dict. |
| `compile TEXT` | Gives a command that renders the template: `CMD DATA`. The same text gives the same command. |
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

## Errors

A template with a block that has no close, a close of the wrong block, an `else` outside a block, a tag with no end, or an unknown helper or partial gives an error with the code `ZTCL TEMPLATE`.

## Tests

`tests/template/cases.txt` has the cases. `tests/template/run.tcl` runs them in ztcl, and in tclsh 8.6 with the file of the package as its argument.
