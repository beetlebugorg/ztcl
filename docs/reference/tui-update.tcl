# The command reference: tui::update. The format is in
# docs/dev/reference-format.md.

command tui::update {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::update}
    summary {Lays out the widgets and draws them into the grid of cells.}
    description {
        It reads the variable of each `-textvariable` first. `tui::snapshot`, `tui::send`, and `tui::click` lay out too, so a script needs `tui::update` only to draw at a moment of its own.
    }
    returns {An empty string.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::update} {}
    error {tui::update now} {wrong # args: should be "tui::update"} {TCL WRONGARGS}
}
