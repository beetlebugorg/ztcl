# The design of the shell, round 1

This note is for the owner to read before the build. It shows each state of the new shell of `ztcl` and `ztk` as a picture, and it gives the rules of the screen, the assistant, the system view, and the questions that need an answer. The pictures come from `src/shell/design.zig` (`ztcl --shell-shots DIR`), on the cell grid of `src/tui/screen.zig`, so the build draws them with the same code.

Plain `ztcl` and plain `ztk` (no script, a terminal) start this shell. `ztk` also opens its window, as `wish` does. The shell becomes a library entry, `shell.run(interp, options)`, with a table of completion providers, so ztk adds its own (widget paths, the options of `configure` with their current values, the sequences of `bind`, and the names of images and fonts).

## The rules of the screen

- The prompt line keeps its row while the user writes one command. Each transient part draws in a fixed region under the prompt: the completion menu, the usage line, the proposals of the assistant, and the watches. Enter or Esc erases the region, so nothing transient goes into the scrollback.
- An overlay (the help, the search of the history, the consent of a model) covers the rows above the prompt, and Esc gives them back as they were.
- Each frame goes out as a diff of the cells (`Screen.flush`), so a key that changes one cell writes a few bytes. A resize lays out the region again from the prompt row.
- The terminal has 24-bit color, 256, 16, or none, and the shell has an ASCII form. The Windows console and ConPTY work as Linux and macOS terminals do.
- Vim keys stay, and the prompt shows the mode.
- The prompt row shows the meter of the limits on its right: the compute units and the memory against the limit. The setting `meter` is `always` (the default), `near` (only when a use is near its limit), or `never`.

## The states

The completion menu opens at the start of the word. Each row has a mark of its kind (command, subcommand, option, variable, proc, namespace, file, widget path), the name with the matched letters marked, and one line of the reference. The match is fuzzy, typing filters it, and Tab inserts the common prefix first.

![The completion of a subcommand](../images/shell/complete-dark.svg)

![The completion of an option](../images/shell/complete-option-dark.svg)

In the arguments of a command, the region shows its usage from the reference, with the current argument in bold and the options already given marked.

![The usage line](../images/shell/usage-dark.svg)

F1 (or Alt-H, or `?word`) opens the reference entry with its examples. Enter puts an example in the editor.

![The help overlay](../images/shell/help-dark.svg)

The editor colors each word as the user types, marks the pair of the bracket at the cursor, and marks an open brace, bracket, or quote that has no close. Enter adds a line until the command is whole, and Alt-Enter always adds a line. A new line takes the indent of the block. A paste goes in as text and does not run.

![A command of many lines](../images/shell/edit-dark.svg)

The newest command of the history that starts with the text shows in grey after the cursor: Right takes it, and Alt-Right takes one word. Ctrl-R opens a fuzzy search of the history, with the commands of this folder first. The history file needs the capability `file`, so the library default keeps no history.

![A suggestion of the history](../images/shell/history-dark.svg)

![The search of the history](../images/shell/history-search-dark.svg)

A result shows its shape: a list, a dict, or a nested value, cut with "… N more", which a key expands. Each result shows its time and the compute units that it used. An error shows its message, its errorCode, the line with a caret, and errorInfo folded.

![A result](../images/shell/result-dark.svg)

![An error](../images/shell/error-dark.svg)

## The assistant

### A: offline, always on

The assistant needs no model. It reads the reference and the state of the interpreter:

- an unknown command, subcommand, or option gets "did you mean", by edit distance;
- a common error gets a fix: an open brace or quote, `wrong # args` with the usage, an unknown variable with the near names, a missing `package require`;
- `?? words` searches the reference by its words, and ranks the entries with their examples.

Each proposal goes in the region, and a key puts it in the editor. Nothing runs without Enter.

![Did you mean](../images/shell/assist-fix-dark.svg)

![A search of the reference](../images/shell/assist-search-dark.svg)

### B: a model, off by default

A setting turns on one provider, with one small protocol: a request (`ask`, `explain`, `fix`, or `complete`, with its context) and an answer (the proposed code and one to three lines of text, streamed). The providers:

- a local program, with JSON lines on its standard input and output;
- the code harness of the machine (`ztcl code`, the MCP path);
- an HTTPS API with the key of the user.

ztcl ships no model and adds no dependency. The provider needs a capability of the embedder (`exec` or `socket`), so the default interpreter has none, and a test proves it (rule 3). A line that starts with `??` asks in words: with no model, assistant A searches the reference, and with a model on, the model answers. After an error, Alt-F asks for the cause and a fixed command. The answer is a proposal with the mark ✦: Enter puts it in the editor, and it runs only on a second Enter. Esc cancels, and each request has a time limit.

The context of a request is the line, the error text, the names of the variables, procs, and packages (never their values), and the reference entries involved. The first request shows exactly that and asks. The setting changes the shell only, never a script (rule 4).

![A question in words](../images/shell/assist-ask-dark.svg)

![The first question](../images/shell/assist-consent-dark.svg)

### C: the shell for an agent (note only)

The reverse: the session of the shell as an MCP server, with the tools of `ztcl debug --mcp`, so an agent reads the state and proposes a command into the editor. The user still presses Enter. No build in this round.

## The system view

The shell sees the whole program, as a shell into the kernel of Tcl. A family of commands that start with `:` never clashes with Tcl, since no Tcl command has that name:

| Command | What it shows or does |
|---|---|
| `:ps` | The tree: the main interp, child interps, threads, isolated threads, VMs, and wasm instances, with their state, memory against the limit, units, and capabilities (the data model of `--observe`, in the process: no socket). |
| `:enter NODE`, `:leave` | The context of the prompt: eval, completion, and help run there (a child interp: eval in it; a thread: `thread::send`; a VM: exec in the guest). A context never gains a capability. |
| `:ns`, `:procs`, `:vars`, `:chans`, `:events`, `:coros` | The inspectors: shaped lists with completion; a proc shows its body in the overlay. |
| `:limits`, `:caps` | The limits and the capabilities of the context: show them, and lower or raise them within the bounds of the parent. |
| `:watch var\|proc`, `:unwatch` | Live writes and calls in the region while the user types. |
| `:help` | The list of these commands. |

![The tree of the program](../images/shell/system-dark.svg)

![A context with a watch](../images/shell/context-dark.svg)

ztk adds the widget tree, the bindings, the fonts, the images, and the event queue through the provider table.

![The provider of ztk](../images/shell/ztk-dark.svg)

## Attach to a running program (note only, no build before a yes)

`ztcl shell PID` would attach this shell to a running program. `--observe` is read-only by design; attach is full control, so it is its own opt-in at the start of the program (`--shell[=ADDRESS]`), for the same user, with a token, off by default, and absent in the library default (rule 3). Each attach writes an audit line.

## Fallbacks

![16 colors](../images/shell/complete-16-dark.svg)

![No color](../images/shell/complete-mono-dark.svg)

![ASCII](../images/shell/complete-ascii-dark.svg)

## The web shell

The shell of the site (`web/ztcl-shell.mjs`) runs the same Zig through `zig build wasm-shell`, with its terminal in the page, so it gets the same region, menu, help, and assistant A. Assistant B there is off, since the page has no capability of `exec` or `socket`.

## Motion

The menu and the region open with a short ease, and results ease in, through the frame scheduler of `ztcl::tui` (docs/dev/tui.md, stage 1b). `-motion reduced` and NO_MOTION turn it off.

## The answers of the owner

1. A question in words is a line that starts with `??`. Alt-A and `?:` are gone.
2. The meter of the limits has the setting `meter`: `always` (the default), `near`, or `never`.
3. The history: open. The build starts with one file of the user, with the folder of each entry.
4. Attach (`--shell`): open. The build leaves it for later.

## Tests

`tools/test/shell-tui.tcl` runs the shell on a PTY with `ztcl::pty` and `ztcl::vt`, and checks the cells of each state of this note. The pictures come from `--shell-shots`, and a unit test draws each one in each theme.
