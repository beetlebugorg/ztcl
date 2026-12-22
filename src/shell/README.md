# `src/shell`: the interactive shell

This folder is the prompt that you get when you run `ztcl` with no file. It has a line editor with colors, history, Tab completion, and a line of help under the command. The web page of the docs and the terminal widget of ztk use the same shell.

## How it works

The path of the keys `l`, `l`, Tab, Enter:

1. `loop` in `shell.zig` puts the terminal in raw mode (`term.zig`) and reads bytes. Each read goes to `feed`.
2. `keys.zig` turns the bytes into keys. An arrow key is several bytes, so `next` gives a key only when its bytes are complete.
3. `Editor.handle` in `editor.zig` changes the text and the cursor for `l`. It returns an action, such as `.complete` for Tab or `.accept` for Enter. The editor does no input and no output.
4. For `.complete`, the shell asks the interpreter for the commands that start with `ll`, and it fills in `llength` or opens a menu.
5. `draw` builds a frame with `render.zig`: the prompt, the command with the colors of `highlight.zig`, and the region under it with the usage line of `usage.zig`. `Screen.update` writes only the bytes that differ from the last frame.
6. For `.accept`, `run` puts the terminal back to its normal mode, runs the command with `eval`, and prints the result or the error. A command that is not complete gets a new line in place of a run: `info complete` decides.

## Where to look

| To change | Open |
|---|---|
| What a key does | `editor.zig` |
| How bytes become keys | `keys.zig` |
| What Tab offers | `candidates` in `shell.zig` |
| The help line under the command | `usage.zig` and `usageRows` in `shell.zig` |
| The synopsis of a command | `docs/reference/`. The build makes the table that `reftable.zig` reads. |
| The colors of a command | `highlight.zig` for the rules, `render.zig` for the themes |
| How a result prints | `printResult` in `shell.zig` |
| The history file | `history.zig` |
| Raw mode and the size of the window | `term.zig`, and `term_web.zig` for WebAssembly |
| The command `shell` of `~/.ztclrc` | `cmdShell` in `shell.zig` |

## What to watch out for

- The shell asks the interpreter questions while the user types. Use `probe` for a question. It puts back `errorInfo`, the result, and the compute limit, so the state of the user does not change.
- `feed` is the entry for a program with its own terminal. Such a program sets `term.out` and calls `begin`, `feed`, and `resize`. Do not read or write the real terminal outside `term.zig`.
- The user can type a command that ends the program or changes the terminal. The command runs with the terminal in its normal mode.
- The cursor moves by grapheme clusters, and a character can be two columns wide. Use `text.zig` for each width and each move.
- `design.zig` draws the pictures of the design page. It is no part of the running shell.
- With `TERM=dumb` or no terminal, the program does not use this folder.

## How to test it

```sh
zig build test-shell     # the editor, the history, the colors, and the screen, with no terminal
```

`tools/test/shell-pty.tcl` and `tools/test/shell-tui.tcl` run the real program in a pseudo-terminal. [shell.md](../../docs/shell.md#tests) has the commands. `ztcl --shell-shots DIR` writes pictures of the shell.

## More

- [shell.md](../../docs/shell.md): the keys and the settings for a user.
- [shell-design.md](../../docs/dev/shell-design.md): the rules of the screen and the states.
