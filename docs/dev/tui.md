# ztcl::tui: a terminal twin of ztk

This is the design of `ztcl::tui`, a module that draws a user interface of widgets in a terminal, with the commands and the shape of Tk. It is the terminal twin of ztk: a script of the common subset runs in a window under ztk and in a terminal under `ztcl::tui`. `ztcl top` (docs/observe.md) is its first user. Section 11 has the open questions, each with a recommended answer.

## 1. Goals and non-goals

Goals: a Tk-shaped API for a terminal; one script for both front ends in the common subset; output that writes only the cells that change; true color down to mono, Unicode down to ASCII; exact tests and pictures with no terminal; the sandbox rules of ztcl.

Non-goals: each option of each Tk widget; pixel graphics; fonts; several top-level windows; a curses binding. The terminal is a grid of cells, and the module does not pretend otherwise.

## 2. User view

```tcl
package require ztcl::tui
tui::label .title -text "Backups" -style bold
tui::listbox .jobs -height 8 -listvariable ::jobs
tui::button .run -text "Run" -command runJob
tui::pack .title -anchor w
tui::pack .jobs -fill both -expand 1
tui::pack .run -anchor e
tui::bind . <q> { set ::done 1 }
vwait ::done
```

The commands are in the namespace `tui`. `tui::install` also makes the global names of Tk (`label`, `button`, `pack`, `bind`, `focus`, `winfo`, `tk`), so a Tk script of the common subset runs as it is:

```tcl
if {[catch {package require Tk}]} { package require ztcl::tui; tui::install }
label .title -text "Backups"
pack .title
if {[tk windowingsystem] eq "tui"} { bind . <q> exit }
```

`tk windowingsystem` gives `tui`. ztk gives `x11`, `win32`, or `aqua`, as Tk does, so a script tells the two apart with one query.

## 3. Widgets

The first stages have the widgets that a tool in a terminal needs. Sizes are in cells: `-width` and `-height` count columns and rows, as `-width` of a Tk label counts characters.

| Widget | Options in the subset | Stage |
|---|---|---|
| `frame`, `labelframe` | `-width`, `-height`, `-borderwidth` (0 or 1: a box of lines), `-text` (labelframe), `-padx`, `-pady` | 1 |
| `label` | `-text`, `-textvariable`, `-anchor`, `-justify`, `-width`, `-foreground`, `-background`, `-style` | 1 |
| `button` | `-text`, `-command`, `-state`, `-underline` (the key with Alt) | 1 |
| `entry` | `-textvariable`, `-width`, `-show`, `-state`, `-validate`, `-validatecommand` | 1 |
| `listbox` | `-listvariable`, `-height`, `-selectmode`, `-yscrollcommand`; `curselection`, `see`, `activate` | 1 |
| `scrollbar` | `-orient`, `-command`; `set`, `get` | 1 |
| `checkbutton`, `radiobutton` | `-text`, `-variable`, `-value`, `-command` | 2 |
| `ttk::treeview` | `-columns`, `-show`, `-height`; `insert`, `item`, `selection`, `heading` | 2 |
| `ttk::notebook` | `add`, `select`, `tab` | 2 |
| `text` | `insert`, `delete`, `get`, `see`, tags with a style; read-only by `-state` | 2 |
| `canvas` (lite) | `create rectangle`, `line`, `text`, and `create chart` (a sparkline, bars, or braille dots: 2x4 dots in each cell) | 2 |

`-style` takes the cell styles: `bold`, `dim`, `reverse`, `underline`. A color is a Tk color name or `#rrggbb`; the module steps it down for the terminal (section 6). The look follows the terminal: the default foreground and background of the terminal, and a light or a dark set of accent colors from `tui::theme light|dark|auto` (auto asks the terminal for its background, with a timeout, and takes dark with no answer).

## 4. Geometry

`pack`, `grid`, and `place` work as in Tk, in whole cells. A distance in pixels (`-padx 8`) becomes cells at 8 pixels for each column and 16 for each row, so a Tk script keeps its proportions. `flex` (the CSS flex layout of ztk) comes in stage 2 with the solver of section 9. A resize of the terminal runs the layout again, and the widgets get `<Configure>`.

## 4b. Outside the common subset

The terminal front end matters where a tool runs in a terminal: over SSH, or as a program of `ztcl`. So the aim is a common subset for scripts written for both front ends, not each Tk app. Most Tk apps use parts that a terminal does not have, and ztk is the way to run them. For a script outside the subset:

| Kind | Examples | In the terminal |
|---|---|---|
| Look only | `-font`, `-relief`, `-cursor`, pixel padding, `-highlight*`, a color that the terminal cannot show, the option database, `ttk::style`, `wm geometry` | Accepted and ignored. One table in the code lists these options. |
| Mapped | `ttk::combobox` (a drop-down), `spinbox`, `scale` (a slider), `ttk::progressbar`, `menu` and `menubutton` (a menu bar with pull-downs), `toplevel` (an overlay, one at a time, modal), `tk_messageBox`, `tk_dialog`, `tk_getOpenFile`, `tk_getSaveFile`, `tk_chooseDirectory` (dialogs of the terminal; the file dialogs need the capability `file`), `wm title` (the title line), the `ttk::` names of the plain widgets | A terminal form, in stages 2 and 3. |
| No terminal form | canvas items past the lite set, photo and bitmap images, embedded windows, `send`, and libraries built on them, such as Tablelist and BWidget | An error at the call, with the command, the line, and the reason. `tui::configure -missing placeholder` draws a labeled box in place of a missing widget instead, so a larger script still starts. |

`ztcl tui check FILE ...` lists each widget, option, and command of a script as works, ignored, mapped, or not available, from a scan and a dry run on the test backend, with an exit code for CI. `docs/modules/tui.md` has one table, generated from the code, with each widget and command of Tk 9 and its state.

The look-only table, the errors, and the generated table come in stage 1, the check in stage 2, and the mapped widgets in stages 2 and 3.

## 5. Events, focus, and keys

`bind` takes the event names of Tk that a terminal has: `<Key>`, `<KeyPress-x>`, `<Return>`, `<Escape>`, `<Tab>`, `<Up>` and the other arrows, `<Prior>`, `<Next>`, `<Control-x>`, `<Alt-x>`, `<Button-1>` to `<Button-3>`, `<ButtonRelease-1>`, `<MouseWheel>`, `<Motion>`, `<Configure>`, `<FocusIn>`, `<FocusOut>`, `<Destroy>`, and virtual events (`event add`, `event generate`). `%x` and `%y` are cells. The binding tags, `break`, and `continue` work as in Tk.

Tab and Shift-Tab move the focus in the order of creation, as `tk_focusNext`. The widget with the focus has a mark besides its color (a reverse field or a `›`). The mouse comes from the SGR mouse mode (1006) where the terminal has it. Keys come from the decoder of the shell (`src/keys/decoder.zig`).

## 6. Output

The kit draws each frame into a grid of cells (`src/tui/screen.zig`, now in PR (c) of the observe panel) and writes only the cells that changed, with one cursor move at the start of each run of changes. It never writes the last cell, so the screen does not scroll. Colors step down from 24-bit to the 256 colors, the 16 colors, or none: `COLORTERM`, `TERM`, and `NO_COLOR` decide, and `tui::configure -colors` can set it. Each state that a color shows has a second cue, a mark or a style, so the 16 colors and mono keep the meaning. `-ascii` maps the box, block, and chart characters to ASCII.

The module takes the terminal on its first frame: raw mode, the alternate screen, a hidden cursor, and UTF-8 on the Windows console. It gives the terminal back at each end: `destroy .`, the end of the interpreter, an error out of the event loop, a limit of the sandbox, and `exit`. On Linux and macOS, SIGINT, SIGTERM, and SIGTSTP also give it back (and SIGCONT takes it again). A crash of the process still leaves the terminal in raw mode; `reset` repairs it, and the docs say so.

## 7. Sandbox

- The capability `tui` turns the module on. It is off by default and only an embedder turns it on (rule 3): the module reads the keys and writes the terminal of the process. The `ztcl` program has `--allow tui`, and `ztcl top` turns it on for its own panel. A child interp has it only when its parent has it. The event loop needs the capability `event`.
- With no terminal (no TTY, or a library embed), `package require ztcl::tui` works, and the first frame goes to the test backend of section 8 until the embedder gives an output: an embedder can draw into its own grid of cells.
- Limits (rule 5): the grid is at most 1,000 by 1,000 cells; the widgets, their text, and the grid count as memory of the interpreter; a frame costs compute units for each cell that changed; a script that never enters the event loop draws nothing. A frame never blocks on a slow terminal for longer than its write: the module drops frames, not input.
- Determinism (rule 4): with the test backend, the output depends only on the script and on the keys of `tui::send`.

## 8. Tests and pictures

The test backend has no terminal. `tui::send {Down Down Return}` feeds keys and mouse events, `tui::update` lays out and draws, and `tui::snapshot -text`, `-svg -theme light|dark`, or `-cells` gives the screen. The SVG has a rect for each run of a background and of a block character, and a text for each word, so the columns stay right with any monospace font. The pictures of the docs come from it, and a check of the CI draws them again and compares (as `ztcl top --shots` does now).

`ztcl::vt` is the terminal of the tests that check the real output: a test writes the escape output of a frame into a `vt` handle and compares its rows with `tui::snapshot -text`. So the diff, the cursor moves, and the colors are checked as a terminal reads them. `tools/test/observe-tui.tcl` already does this for `ztcl top` on a pseudo-terminal (`ztcl::pty`). The module does not take its grid from `ztcl::vt`: `vt` keeps the state of a terminal that reads escapes (libghostty-vt), and the kit needs a grid that it writes.

## 9. Layering and the layout code

- ztcl never imports ztk. ztk imports ztcl (as today).
- `src/tui/` is a new area `tui`: the grid, the widgets, the layout, and the terminal I/O, above `core`, `os`, and `sys`, and beside `stdcmd`. The commands are in `src/tui/cmd.zig`, with the page `docs/modules/tui.md` and entries in `docs/reference/`. The terminal part (`src/shell/term.zig`: raw mode, the size, reads with a timeout, the console of Windows) moves to `src/tui/term.zig`, and the shell imports it from there.
- The flex solver of ztk (`ztk/src/flex_solve.zig`, 473 lines) has no widget and no Tcl: the sizes go in, the rectangles come out. Recommended: it moves to ztcl as `src/layout/flex_solve.zig` (area stdlib), and ztk imports it through the ztcl module, so one copy serves both. `pack` and `grid` of ztk are tied to its widgets, so the terminal has its own small `pack` and `grid` on cells in stage 1; a later step can split a pure core out of ztk's `grid.zig` in the same way, when the two need the same rules.

## 10. Stages

| Stage | Content | Done when |
|---|---|---|
| 0 | The observe panel of `ztcl top` in Zig on `src/tui/` (PR (c)): the grid, the diff, the depths, ASCII, SVG, the term fixes for Windows | The panel runs on a PTY in the tests, and its pictures are in docs/observe.md |
| 1 | `ztcl::tui` core: capability, terminal take and give back, test backend, `frame`, `labelframe`, `label`, `button`, `entry`, `listbox`, `scrollbar`, `pack`, `grid`, `bind`, `focus`, `event`, `tk windowingsystem`, `tui::install` | The scripts of the page run under the test backend and on a PTY; pictures in light and dark |
| 2 | The rest of section 3, `flex` with the shared solver, the mouse, `tui::theme auto` | A script of the common subset runs under ztk and under `ztcl::tui`, with a test that runs both |
| 3 | `ztcl top` in Tcl on `ztcl::tui`, built into the `ztcl` program | The pictures of docs/observe.md stay the same |

## 11. Open questions

1. Does `ztcl top` wait for stage 1 to ship? Recommended: no. Stage 0 ships it in Zig on the same grid and pictures, so the observe release does not wait; stage 3 ports it to Tcl.
2. Are the commands global by default? Recommended: no. They are in `tui::`, and `tui::install` makes the global names, so a script that has both Tk and `ztcl::tui` chooses.
3. Does the flex solver move to ztcl? Recommended: yes (section 9), in a PR of both repositories before stage 2.
4. Does `tui` imply `event`? Recommended: no. Each capability stays one switch; the docs say that a panel needs both.
5. Images in the terminal (kitty, iTerm2, sixel)? Recommended: later, behind a query of the terminal with a timeout, for the frame of a ztk app in the observe panel.
6. Mouse by default? Recommended: on, with `tui::configure -mouse 0` to leave the selection of text to the terminal.
