# The command reference: tui::snapshot. The format is in
# docs/dev/reference-format.md.

command tui::snapshot {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::snapshot ?-text|-svg? ?-theme dark|light?}
    summary {Gives the screen of the widgets as text or as a picture in SVG.}
    description {
        The text has one line for each row of the grid, with no space at the end of a line. The SVG draws the cells with the colors of a dark or a light terminal; the pictures of the docs come from it.
    }
    returns {The text or the SVG.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::configure -size {6 1}; tui::label .s -text grid; tui::pack .s; tui::snapshot} { grid
}
    error {tui::snapshot -theme sepia} {bad theme "sepia": must be dark or light} {TCL LOOKUP INDEX theme}
}
