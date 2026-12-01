# The command reference: tui::focus. The format is in
# docs/dev/reference-format.md.

command tui::focus {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::focus ?PATH?}
    summary {Gives or sets the widget that takes the keys.}
    description {
        With no PATH, gives the widget with the focus, or an empty string. Tab and Shift-Tab move the focus among the buttons that are not disabled, in the order of creation.
    }
    returns {The path of the focus, or an empty string.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::button .a -text A; tui::button .b -text B; tui::pack .a .b; tui::send Tab; tui::focus} {.a}
    error {tui::focus .nope} {bad window path name ".nope"} {TK LOOKUP WINDOW .nope}
}
