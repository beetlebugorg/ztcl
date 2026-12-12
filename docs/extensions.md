# Extensions of ztcl inside the standard commands

Some standard commands of Tcl have a subcommand or an option that only ztcl has. Each one is marked "ztcl only, since VERSION" on its page of the command reference, in the shell help, and in `ztcl doc`. VERSION is the first release of ztcl that has the item.

An extension has these rules:

- A script that does not use it runs the same in Tcl and in ztcl.
- It is not in the list of the error "bad subcommand ...: must be ...", so the text of each error is the same as in Tcl.
- A subcommand is only the whole word. A prefix of it is not an abbreviation, so no abbreviation of Tcl changes.
- An item of a module that has its own command, such as `ztcl::file`, stays in the module.

The docs build makes the table below from the command reference with `tools/refdoc.tcl tables`. The word `ztcl VERSION` on an item of the reference puts it in the table ([format](dev/reference-format.md)).

[//]: # (extensions)
[//]: # (end extensions)
