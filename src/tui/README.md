# Widgets in a terminal

This folder draws user interfaces in a grid of character cells. The lower half, `screen.zig` and `widgets.zig`, is a drawing kit with no Tcl. `ztcl top` and the shell use it. The upper half, `app.zig` and `cmd.zig`, is `ztcl::tui`: labels, buttons, and frames with the commands of Tk, such as `tui::button` and `tui::pack`.

`ztcl::tui` has only its test backend today. A script sends keys with `tui::send` and reads the screen as text with `tui::snapshot`. It does not draw on a live terminal yet.

## How it works

A key press on a button:

```tcl
tui::button .run -text Run -command {puts hi}
tui::pack .run
tui::send {Tab Return}
```

1. `cmd.zig`: `cmdSend` turns each word into an event, and gives it to the widget with the focus.
2. `dispatch` runs the bindings in the order of Tk: the widget, its class, the toplevel `.`, and `all`. `break` in a script stops the rest.
3. Tab has no binding, so the rule for `all` moves the focus to the button (`focusNext` in `app.zig`).
4. Return reaches the button. The behavior of its class runs the `-command` script.
5. `tui::snapshot` calls `refresh`. It computes the places (`layout`), draws each widget into the cells of `screen.zig`, and `plain` gives the text.

A program on a real terminal, such as `ztcl top`, calls `flush` of `screen.zig`. It writes only the cells that changed since the last frame.

## Where to look

| To change | Open |
|---|---|
| An option or a `tui::` command | `cmd.zig` |
| How widgets are placed or drawn | `app.zig`: `layout` and `drawOne` |
| Keys, mouse, and bindings | `cmd.zig`: `dispatch` and `cmdBind` |
| Colors, wide characters, or the output to a terminal | `screen.zig` |
| A sparkline, a meter, or a box | `widgets.zig` |

## What to watch out for

- A script can destroy the widget of its own event, and `App.destroy` frees the widget at once. Code that runs a script must find the widget again by its path before it reads it. `dispatch` in `cmd.zig` has no such lookup: it reads its widget after each binding. No test in `cmd_tests.zig` destroys a widget from its own binding, so this path is not proven safe.
- An emoji or a Han character fills two cells. The second one has width 0. Write through `put`, which keeps the two halves together.
- Sizes are in cells. An option that only changes the look in Tk, such as `-font`, is accepted and has no effect. An option with no form in a terminal, such as `-image`, is an error.
- The state of an interpreter is in `Interp.tui_state`. `closeAll` frees it, and `Interp.deinit` and `reset` call it.
- The commands are behind the capability `tui`. It is off by default.

## How to test it

```sh
zig build test
```

`cmd_tests.zig` runs scripts on the test backend and compares the cells. `screen.zig`, `app.zig`, and `widgets.zig` have their own tests.

## Read more

- [`ztcl::tui`](../../docs/modules/tui.md): the commands
- [The design](../../docs/dev/tui.md), with the stages that are not built yet
