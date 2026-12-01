# The command reference: tui::pack. The format is in
# docs/dev/reference-format.md.

command tui::pack {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::pack PATH ?PATH ...? ?-option value ...?}
    summary {Places widgets in their parent along a side of the free space, as the packer of Tk.}
    description {
        The options: `-side` (`top`, `bottom`, `left`, or `right`), `-fill` (`none`, `x`, `y`, or `both`), `-expand`, `-anchor`, `-padx`, and `-pady`. A distance is in pixels of Tk, at 8 pixels for each column and 16 for each row, or in cells with a `c` at the end. `tui::pack forget PATH ...` removes widgets from the layout, `tui::pack info PATH` gives their options, and `tui::pack slaves PATH` gives the packed children.
    }
    returns {An empty string, or the result of the subcommand.}
    page modules/tui/
    see {tui::label tui::button}
    example {tui::label .a -text A; tui::label .b -text B; tui::pack .a .b -side left; tui::pack slaves .} {.a .b}
    error {tui::pack .a -side up} {bad side "up": must be top, bottom, left, or right} {TCL LOOKUP INDEX side}
}
