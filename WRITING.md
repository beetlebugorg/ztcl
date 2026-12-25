# Writing

<!-- shared: start -->
These rules apply to commit messages, PR bodies, code comments, and docs.

Say what changed and why. Leave out summaries of the work, reflection on it, and statements of its significance.

## Write for a reader who was not there

A title, a message, an issue, or a page must make sense to a person who has not seen the work. This comes before every other rule here. When a short sentence is not clear, write a longer one.

- **A title says what was wrong or what is new, and where.** A person who reads only the title knows what changed.
- **Name a thing as a user knows it.** The name of a function or of a test goes in the body.
- **Do not hide the subject behind a small verb.** Titles that start with Give, Take, Put, Keep, or Let often say nothing. Fix, Add, Remove, Show, and Speed up say more.
- **Before you publish, read the title alone.** If it is a riddle, write it again.

| Not clear | Clear |
|---|---|
| Take a buoy for the Lab test of a changed picture | Fix a Lab test that no longer saw the picture change |
| Give the handle of a gone widget to the next one | Reuse the handles of deleted widgets, so that long runs do not stop |
| Show the press of a tap between two steps | Fix quick taps that a game missed |

## Open with who does what

The first words of a sentence name the person or the thing, and what it does. A time, a number, or a promise comes after that, as a plain fact. A sentence that begins with the promise makes the reader wait for what happens. This rule is for all text: docs, messages, issues, and what we say to each other.

| Not | But |
|---|---|
| In five minutes, you run a script. | Here you run your first script. It takes about five minutes. |
| With one command, you have a chart. | `tile57 bake` makes the chart. |
| After three rounds and 40 tests, it is done. | The repair is done. It took three rounds. |

A condition, a place, or a step may stand first, when the sentence is only true there: "If the build stops, read the last line." "In a table, leave the reason out." An instruction or a title begins with its verb. A true story may set its scene one time: "One evening, all buoys were gone."

## Avoid these constructions

- Reversals: "Pinned, not changed." State the thing and drop the contrast.
- Dramatic negatives: "And ran nothing."
- Aphorisms and figures of speech.
- Fragments for emphasis. Write the full sentence.
- Personified subjects: "The fix buys us." Code does not speak, know, want, or think. Only a person does. Write what the program or the file does:

  | Not this | This |
  |---|---|
  | One file says what is in the window, and the other says how it looks. | The script puts the widgets into the window, and the stylesheet sets their colors and fonts. |
  | ztk cannot know that you meant `TButton`. | ztk finds no widget with the name `Tbutton`. |
  | `tile57 cells` tells you the scale. | `tile57 cells` prints the scale. |
  | A map thinks in zoom levels. | A map uses zoom levels. |
  | MapLibre wants the symbols in one file. | MapLibre reads the symbols from one file. |
  | S-52 asks for a line. | S-52 requires a line. |
- Filler verbs: carries, takes, brings, lands, sits. Use has, is, or goes in. "Takes" is correct for time: "It takes five minutes."
- Editorial asides: "Worth noting."
- Lists of three built for rhythm.
- Human verbs for code. Code does not know, say, want, decide, or refuse. Name the mechanism.

## Voice

Use US English. Write a number of five or more digits with commas between the groups of three digits: 10,000, 37,413, 1,000,000. Do not separate the groups with spaces. Leave numbers in code, in test data, and in program output as they are. Use present tense for what the code does and past tense for what it did. Keep sentences short and active, with one idea in each. Do not use em dashes. Do not join two clauses with a semicolon for effect.

## The voice of a guide

A guide is a page that somebody reads from top to bottom: a quick start, a lesson, a how-to, or the first part of a module page. Write it as you would explain it to a colleague who sits beside you.

- **Begin with the reader and the reason.** One or two sentences say what the reader can do after this page, or what goes wrong without it. The command comes after that.
- **Say "you".** The reader does things, and the page helps.
- **One idea in a paragraph, two to four sentences.** Then a blank line, an example, or a new heading.
- **A heading says what the reader gets.** "Stop a script that runs forever" says more than "Set limits".
- **Explain why, one time.** A rule with its reason stays in the memory. A rule without one gets forgotten, or broken.
- **Tell what really happened, when it helps.** One true, short story explains a rule better than three paragraphs. Never make one up. A story is in the past tense, and it may tell of an old fault. The rest of the page says what is true today.
- **Say what does not work, in the same calm voice.** A limit that stands in the text costs a minute. One that the reader finds alone costs an evening.
- **Stop when it is said.** No summary at the end, no "happy coding", and no praise of the product.

A guide may use a picture in words when it makes something clear, at most one on a page. It may end a part with one short sentence, if it is true and says something new. "Avoid these constructions" holds for the rest.

**What this does not change:** a reference page, a table, an error text, and a commit message stay plain and exact. A person who looks up an option wants the option. Each fact, number, and example of a page stays correct when its voice changes, and the checks of the examples run again.

## Commit messages

Keep the subject under 72 characters. Wrap the body at 72. Give what changed and the one fact a reviewer needs. The last line is `Agent: NAME (ROLE)`, for the agent that made the change. Git adds the owner as the co-author by itself. Add no other attribution trailers, no session links, and no references to ignored paths.

## PR bodies

Do not hard wrap. Put one paragraph on each line.

## Before you publish

Search for these strings. Justify or remove each hit: `—`, `, not `, `nothing`, `would`, `carries`, `takes`, `worth`, `which is`.

## Scope

Do what the task asks. Ask before you fix an adjacent problem.

## Claims

Write only facts that you checked. If you cannot check a fact, say so in the sentence.
<!-- shared: end -->

## Terms of this project

The limit of CPU work is the compute limit, and it counts compute units. Use these two terms in code, docs, and messages. Do not call the limit a step limit or fuel, and do not call a unit a step. [Limits](docs/limits.md#the-compute-limit) defines a compute unit.

The forms of ztcl and ztk have five names, the same in both projects ([Programs, SDKs, and runtimes](docs/sdks.md)). A program is a file that you run, such as `ztcl` or `ztk`. An SDK is a set of files that a program in another language links: a library, its headers, and a pkg-config file. A binding is the code of one language over an SDK. A runtime is a prebuilt program that `ztcl build` or `ztk bundle` puts scripts into. The web build is the WebAssembly files and the JavaScript module. Do not use other words for them, such as kit, toolkit, or package. Tcl uses "kit" for a starkit or a tclkit, so do not use it for an SDK.

The binary `zig-out/bin/ztcl` is the `ztcl` program. Write `ztcl` alone where the sentence is clear. A runner is only a CI runner of GitHub Actions. The runtime is the base binary that `ztcl build` puts a script into (`zig build runtimes`). Do not call the `ztcl` program a runner, and do not call it a runtime.

## Commands in the docs

Each kind of command text has one form on each page of ztcl and of ztk. The two sites follow the same rules, and WRITING.md of each project has the same copy of this section. The tool `doc-style` checks the rules that a script can check. Run it before you push a change of a page:

```sh
# in ztcl
zig-out/bin/ztcl --allow file,channels --tclsh tools/doc-style.tcl
# in ztk
python3 -I tools/doc-style.py
```

| Kind | Form |
|---|---|
| A command, a subcommand, or an option in a sentence | Code: `lsearch`, `ztcl::pdf page`, `-nocase`. Do not use bold, italics, or plain text for a name. The bold label of a list item (``- **`exec`**: TEXT``) is the one exception. |
| A link to a command | The name in code as the link text: ``[`lsort`](../reference/lsort/)``. Link the first name of the command in a section. |
| A placeholder | Capitals: LIST, PATTERN, `?-option VALUE?`. In a sentence, write the placeholder in capitals with no code. Do not write `<name>` or `[-option]`. |
| A synopsis | One line for each form: `command subcommand ARG ?OPTIONAL? ?-option VALUE ...?`. An optional part is in `?...?`, and `...` repeats the word before it. |
| The synopsis of a command page | A `tcl` block after the heading `## Synopsis`. The build shows it as the synopsis of the reference, with each placeholder marked. |
| A command in a section of a module page | A heading of one code span with the synopsis: ``### `ztcl::pdf page DOC ?WIDTH HEIGHT?` ``. The anchor comes from the text, so a heading keeps its anchor when only its form changes. |
| A table of options or arguments | The first column is `Option`, `Argument`, or `Name` (for a mix), with each name in code. The last column is `Description`. `Type` and `Default` go between them. |
| A list of subcommands | A table with the columns `Command` (or `Subcommand`) and `Description`. The first cell of a row is the synopsis in code. |
| A command line of the shell | A `sh` block with no prompt. A comment after `#` is allowed. |
| A command line with its output | A `console` block. Each command starts with `$ `, and each other line is output. The prompt is not part of a copy of the text. |
| The result of Tcl code | A comment `;# RESULT` at the end of the line. Several lines of output go in a `text` block after the code. A page of the reference shows a session (`% COMMAND` and the result) from its `example` lines. Do not write `=>`, `->`, or `→`. |
| A note | An alert: `> [!NOTE]` for a fact to know, `> [!WARNING]` for a risk. Do not use `**Note:**` or other labels. |
| A difference from Tcl or Tk | A section `## Differences from Tcl` (or `Tk`) at the end of the page. A page of the reference has its `diff` and `release` lines. |

The pages of the reference come from `tools/refdoc.tcl`, which has these forms. The tables of a reference page use the same column names: `Argument`, `Option`, `Subcommand`, and `Description`.

The names of a group of the sidebar have one form. A page of one command or module has the command name, such as `ztcl::json`. A page of a group of commands has a short name of the same kind, such as `ztcl::device (WebAssembly)`. A guide has a short phrase, such as "Run programs". A large group has parts by topic, each with a small heading.
