# The interactive shell

`ztcl` with no file starts an interactive shell when standard input and standard output are a terminal. With a pipe, a file, or `TERM=dumb`, the `ztcl` program reads one command for each line, with no editor. The line editor is code of ztcl. It uses no readline, libedit, or ncurses, and it talks to the terminal with termios and ANSI escape sequences.

The [playground](https://beetlebug.org/ztcl/playground/#shell) of the site runs the same shell in your browser. There, ztcl-shell.wasm has the line editor and a terminal of `ztcl::vt`, and the page renders the cells of the terminal on a canvas. That shell has no capability that reaches your computer. It has a few files of the page, and a script can write files there. These files are in memory, and they go away with the tab. `chan pipe` makes a pair of channels in memory. The event loop (`after`, `vwait`, `update`, and `fileevent`) runs on a virtual clock: a wait moves the clock to the next timer at once. Each command can use 10,000,000 compute units. `web/ztcl-shell.mjs` is its JavaScript interface.

## Keys

Emacs keys are the default.

| Key | Action |
|---|---|
| Ctrl-A, Ctrl-E, Home, End | The start or the end of the line |
| Ctrl-B, Ctrl-F, Left, Right | One character back or forward |
| Alt-B, Alt-F, Ctrl-Left, Ctrl-Right | One word back or forward |
| Ctrl-W, Alt-Backspace, Alt-D | Kill a word back or forward |
| Ctrl-K, Ctrl-U | Kill to the end or the start of the line |
| Ctrl-Y, then Alt-Y | Yank the last kill, then an older kill |
| Ctrl-T | Swap the characters around the cursor |
| Ctrl-_ | Undo |
| Up, Down, Ctrl-P, Ctrl-N | The line above or below, and the history at the first or the last line |
| Ctrl-R | Search the history |
| Tab, Shift-Tab | Complete, and in the menu the next or the item before |
| F1, Alt-H | The help of the command at the cursor |
| Ctrl-X Ctrl-E | Edit the command in `$VISUAL` or `$EDITOR` |
| Alt-T | Show the whole `errorInfo` of the last error |
| Alt-I | On the docs site: open the inspector on the last result |
| Ctrl-L | Clear the screen |
| Ctrl-C | Drop the command |
| Ctrl-D | Exit, on an empty line |

`shell mode vi` turns on vim keys. Each command starts in insert mode, and Escape goes to normal mode. Normal mode has counts; the motions `h l w b e W B E 0 ^ $ f t F T ; ,`; the operators `d c y` with a motion, a doubled operator, or a text object (`iw aw i" a" i' a' i( a( i[ a[ i{ a{`); and `x X r R s S p P u Ctrl-R . ~ D C Y i a I A o O`. `"` and a letter name a register. `V` starts the visual mode. `v` opens the command in the editor, as in bash. `j` and `k` move between the lines of the command, and through the history at the first or the last line. The cursor is a block in normal mode and a bar in insert mode, and the prompt has its own color in normal mode.

## Input

- An open brace, bracket, or quote continues the command on the next line, with `info complete` as the test. The whole command edits as one buffer. Each new line gets the indent of the line before, and 4 spaces more after a line that opens a brace. A `}` at the start of a line goes back 4 spaces. Alt-Enter adds a line also when the command is complete.
- In a command of many lines, the outermost brace, bracket, or quote that has no close shows in red, and the region under the command says on which line it is.
- A paste of many lines comes in as one command, with bracketed paste.
- Up with text before the cursor searches the history for that prefix. Ctrl-R searches with fuzzy matching: each character of the query must come in order. Escape keeps the match to edit it.
- A dim hint after the cursor is the newest history entry that starts with the command. Right arrow, Ctrl-F, or End accepts it.
- The region under the command, after a thin rule, shows the transient parts: the usage line and the notices of the editor. The completion menu goes in its place. The shell keeps room for it under the prompt, so the prompt keeps its row while you write, and Enter or Ctrl-C erases it, so it never goes into the scrollback.
- The usage line shows the synopsis of the command at the cursor, from the [command reference](reference/README.md) for a built-in command and from `info args` for a proc, with the argument at the cursor in bold and its number ("argument 3 of 3–4"). A row under it gives the line of the reference of the option at the cursor or of the subcommand, and a last row lists the options of the command, with a check mark on each one given.

![The usage line of regsub](images/shell/live/usage-dark.svg)

- F1, Alt-H, or a line `?NAME` and Enter opens the help of a command: its synopsis, its first sentence, its subcommands and options, and its examples with their results, from the command reference. The help covers the screen, on the alternate screen of the terminal, so Escape, F1, or `q` gives back the rows above the prompt as they were. Up, Down, Page Up, and Page Down scroll it, Tab and Shift-Tab select an example, and Enter puts the example in the line. A line that starts with `??` is no help: it is for the assistant.

![The help of lsort, with an example selected](images/shell/live/help-example-dark.svg)
- Tab completes command names, namespaces, variables after `$`, the subcommands of an ensemble, the options and the subcommands of a built-in command from the command reference, the methods of a TclOO object, and file names when the interpreter has `file` (the `ztcl` program flag `--allow file`). A folder completes with a slash. The second word of a command with subcommands completes only the subcommands. The entries of the command reference and of the interpreter come before the files and the folders in the menu. When only one of them matches, the first Tab puts it in the word, and Tab again goes on to the files. After `source`, `cd`, `open`, and `load`, and after the subcommand of `file`, the files come first. With more than one match, Tab puts in the common start of the first matches and opens the menu under the word: each row has the mark of the kind of the item (`ƒ` a command, `λ` a proc, `›` a subcommand, `-` an option, `$` a variable, `:` a namespace, `/` a file, `▣` a widget, `=` a value), the name with the typed part marked, and one line of the command reference: the first sentence of a command, the parameters of a proc, or the text of a subcommand or an option. Tab and Shift-Tab put the next item or the item before in the place of the word, Enter keeps it in the line and runs no command, Escape closes the menu, and a letter or Backspace filters it. Only the second word of a command gets the subcommands of the command.
- An embedder adds the candidates of its own commands with a completion provider (`Options.provider` of `ztcl.shell.Shell`): a Tcl command that Tab calls with two arguments after the first word of a command, the list of the words before the word at the cursor and that word. Its result is a list of items `{name kind ?description?}`, where kind is `command`, `proc`, `namespace`, `subcommand`, `option`, `variable`, `file`, `widget`, or `value`. When it gives items, the menu shows them in place of the candidates of the shell, with the description in the row. The shell of ztk uses it for the options, the values, and the widgets of Tk.

![The menu of the subcommands of string](images/shell/live/menu-dark.svg)

![The menu of the options of lsort that start with -d](images/shell/live/menu-option-light.svg)
- Colors show commands, strings, braces, variables, comments, and numbers. A command that does not exist shows in red before Enter. A bracket that matches the bracket at the cursor shows in reverse.

## Output

A result prints on its own row. A long list prints one item on each row, and a dict prints its keys in a column. An error prints its message in red, and Alt-T prints the whole `errorInfo`.

## Settings

`~/.ztclrc` runs at the start, in the interpreter. The command `shell` sets the shell:

```tcl
shell mode vi                    ;# or emacs
shell color command "1;34"       ;# a style and its SGR text
shell prompt myprompt            ;# the result of the proc is the prompt
shell history size 5000
shell bind ctrl-o edit           ;# ctrl-x or alt-x; accept, complete, clear-screen, edit, or trace
```

The styles are `plain`, `command`, `unknown`, `string`, `brace`, `variable`, `comment`, `number`, `match`, `prompt`, `prompt_normal`, `hint`, `select`, `menu`, `menu_sel`, `option`, `accent`, `unclosed`, `rule`, `warn`, `key`, and `strong`. The colors are 24-bit with `COLORTERM=truecolor` or `24bit`, in Windows Terminal, and on a Windows console; 256 with a `TERM` of 256 colors; else 16. `COLORFGBG` with a light background picks the colors of a light terminal. `NO_COLOR` in the environment turns the colors off.

The history is in `~/.ztcl_history`, at most 1000 commands by default. A command that starts with a space and a command equal to the last one stay out. Each shell adds its new commands to the file after each command, so two shells share it.

## Platforms

The shell runs on Linux, macOS, and Windows. On Windows it uses the virtual terminal mode of the console, and `tools/test/shell-tui.tcl` runs it on a pseudo console.

## Tests

`zig build test-shell` runs the tests of the editor, the history, the colors, and the screen with no terminal. `tools/test/shell-tui.tcl` runs the `ztcl` program on a pseudo terminal with `ztcl::pty` and checks the cells of `ztcl::vt`: the region, the indent, the erase of the region at Enter and Ctrl-C, and the menu at its word with its keys. `ztcl --shell-shots DIR` writes the pictures of `docs/images/shell/live` from the frames of the shell. `zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/shell-pty.tcl` runs the real runner in a pseudo-terminal and checks the screen, the history file, the rc file, the editor of `VISUAL`, the completion of files and TclOO methods, and a resize of the window.
