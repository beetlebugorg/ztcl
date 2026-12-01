# The command reference: tui::configure. The format is in
# docs/dev/reference-format.md.

command tui::configure {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::configure ?-size {COLS ROWS}?}
    summary {Gives or sets the size of the grid of cells of the test backend.}
    description {
        The size is 1 to 1,000 cells on each side; 80 by 24 at the start.
    }
    returns {With no option, a list of the options and their values; else an empty string.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::configure -size {40 10}; tui::configure} {-size {40 10}}
    error {tui::configure -size {0 10}} {bad size "0 10": must be 1 to 1000 cells} {ZTCL TUI VALUE}
}
