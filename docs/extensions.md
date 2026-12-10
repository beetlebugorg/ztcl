# Extensions of ztcl inside the standard commands

Some standard commands of Tcl have a subcommand or an option that only ztcl has. Each one is marked "ztcl only, since VERSION" on its page of the command reference, in the shell help, and in `ztcl doc`. VERSION is the first release of ztcl that has the item.

An extension has these rules:

- A script that does not use it runs the same in Tcl and in ztcl.
- It is not in the list of the error "bad subcommand ...: must be ...", so the text of each error is the same as in Tcl.
- A subcommand is only the whole word. A prefix of it is not an abbreviation, so no abbreviation of Tcl changes.
- An item of a module that has its own command, such as `ztcl::file`, stays in the module.

The table below is made from the command reference by `tools/refdoc.tcl tables`. The word `ztcl VERSION` on an item of the reference puts it in the table ([format](dev/reference-format.md)).

[//]: # (extensions)

| Item | Since | What it does |
|---|---|---|
| [`split -grapheme`](https://beetlebug.org/ztcl/reference/split/#-grapheme) | 1.0.0-beta.1 | Splits in grapheme clusters in place of characters. |
| [`string length -grapheme`](https://beetlebug.org/ztcl/reference/string/length/#-grapheme) | 1.0.0-beta.1 | Counts grapheme clusters in place of characters. |
| [`string index -grapheme`](https://beetlebug.org/ztcl/reference/string/index/#-grapheme) | 1.0.0-beta.1 | Counts INDEX in grapheme clusters, and gives a whole cluster. |
| [`string range -grapheme`](https://beetlebug.org/ztcl/reference/string/range/#-grapheme) | 1.0.0-beta.1 | Counts FIRST and LAST in grapheme clusters. |
| [`string reverse -grapheme`](https://beetlebug.org/ztcl/reference/string/reverse/#-grapheme) | 1.0.0-beta.1 | Reverses the order of the grapheme clusters, each with its characters in order. |
| [`file sync`](https://beetlebug.org/ztcl/reference/file/sync/) | 1.0.0-beta.17 | Flushes a channel and syncs its file, or syncs a folder. |
| [`interp create -strict`](https://beetlebug.org/ztcl/reference/interp/create/#-strict) | 1.0.0-beta.17 | Hides each command of a capability in a safe child. |
| [`interp create -meter`](https://beetlebug.org/ztcl/reference/interp/create/#-meter) | 1.0.0-beta.1 | Counts the child in a named meter. |

[//]: # (end extensions)
