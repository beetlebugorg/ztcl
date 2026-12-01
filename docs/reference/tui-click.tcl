# The command reference: tui::click. The format is in
# docs/dev/reference-format.md.

command tui::click {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::click X Y ?BUTTON?}
    summary {Gives a press of a mouse button at a cell to the widget there.}
    description {
        The widget gets the focus when it takes it, and the event `<Button-N>` with `%x` and `%y` in the widget. A click with button 1 invokes a button.
    }
    returns {An empty string.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::button .c -text C -command {set ::c 1}; tui::pack .c; tui::click [tui::winfo x .c] [tui::winfo y .c]; set ::c} {1}
    error {tui::click 0 0 9} {bad button "9": must be 1 to 5} {ZTCL TUI VALUE}
}
