# The structure of the pages

Each page of the site has a kind, and each kind has one structure. A
fact has one place: a page links to the place of a fact, and does not
copy it. A generated part comes from a structured source, and a check
fails when the page and the source differ.

## The kinds

| Kind | Source | Written by |
|---|---|---|
| Command reference | `docs/reference/*.tcl` | `tools/refdoc.tcl`: generated |
| Module page | `docs/modules/NAME.md` | a person, with generated tables |
| Guide | `docs/*.md` | a person |
| Course lesson | `docs/learn/` | a person |
| Why page | `docs/why/` | a person, with generated tables |

## The command reference

The reference has the details of each command and subcommand: the
synopsis, the summary, the description, each argument and option, the
return value, the errors, and the examples. Each detail of a command is
in its entry, and nowhere else. The format is in
[reference.md](reference.md).

## A module page

A module page explains a module: what it is for, how its parts work
together, and a complete example. It has these parts, in this order:

1. The heading `# Module ztcl::NAME`.
2. One paragraph: what the module does, and what it is for.
3. A note on the builds that have the module, when not each build has it.
4. A complete example that runs, with its output.
5. The sections that explain the ideas of the module: the handles, the
   units, the event loop, the limits. A section explains an idea, not
   one command.
6. `## Commands`: the table of the commands. The docs build writes it
   between two lines of the page that Markdown shows as nothing:

   ```markdown
   [//]: # (commands ztcl::NAME)
   [//]: # (end commands)
   ```

   An HTML comment does not work here: Flight Manual reads a comment
   line as a directive of the next code block.

   Each row has the synopsis, as a link to the page of the subcommand
   in the reference, and its summary. The table is not in git
   (ztcl#2365): `tools/docs/site.tcl` writes the tables with
   `tools/refdoc.tcl tables FILE`, and the plugin of the site puts each
   one between its lines. Change the reference, not the page. The check
   `module-tables` fails when a line names no entry of the reference, and
   when the page of a module with an entry in the reference has no
   lines of a table. The page `NAME-PART.md` is the page of `ztcl::NAME::PART`.
7. `## Errors`: the error codes of the module and their meaning.
8. `## See also`: the guides and the other modules.

A module page has no section for each command, such as `### parse`: the
options, the arguments, and the errors of a command go in its entry of
the reference.

## A why page

A page of `docs/why/` gives one reason to choose ztcl. It has these
parts, in this order:

1. The heading `# Why ztcl: CASE` and one sentence with the reason.
2. `## Who has this problem`: at most 5 sentences.
3. `## What people use today`: the common tools, by name. A number of a
   tool comes only from `tools/bench/why-numbers.tcl`, with its version.
4. `## What ztcl gives`: a table `Claim | Proof`. A proof is a link to a
   test, a check, a page, or a table of `tools/bench/why-numbers.tcl`.
   A name of a test after `LINK: ` is a text of the linked file.
5. `## Example`: an example that runs, with its output.
6. `## The numbers`, when the page has them: the tables between the lines
   `[//]: # (numbers TABLE)` and `[//]: # (end numbers)`.
7. `## The limits of this claim`: what the claim does not say.
8. `## Next`: at most 5 links.

A why page copies no example and no table from a use-case page. It
links to that page for the long program. A claim about the sandbox says
no more than `SECURITY.md`. The page `guis.md` has the parts 1, 2, 7,
and 8 only, because ztcl has no GUI. The check `why-pages` checks the
form (`tests/why-pages.tcl`), and `doc-examples` runs the examples.
