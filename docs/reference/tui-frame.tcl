# The command reference: tui::frame. The format is in
# docs/dev/reference-format.md.

command tui::frame {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::frame PATH ?-option value ...?}
    summary {Makes a frame: a container of other widgets, with a box of lines with -borderwidth 1.}
    description {
        A frame holds other widgets, which `tui::pack` places in it. Its options: `-width` and `-height` in cells (with none, it asks for the size of its packed children), `-borderwidth` 0 or 1 (a box of lines), `-background`, `-padx`, and `-pady`. The command also makes a command with the name PATH, with the subcommands `configure` and `cget`.
    }
    returns {PATH.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::frame .f -borderwidth 1 -width 8 -height 3; tui::pack .f; tui::configure -size {8 3}; tui::snapshot} {╭──────╮
│      │
╰──────╯
}
    error {tui::frame f} {bad window path name "f"} {TK LOOKUP WINDOW f}
}
