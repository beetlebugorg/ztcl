# The command reference: tui::send. The format is in
# docs/dev/reference-format.md.

command tui::send {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::send KEYS}
    summary {Gives a list of keys to the widget with the focus, as a person at the terminal would.}
    description {
        Each key is a keysym of Tk, such as `a`, `space`, `Return`, `Tab`, `Escape`, `Up`, or `BackSpace`, with `Control-`, `Shift-`, or `Alt-` before it. Each one goes to the bindings and to the behavior of the widget: Return and space invoke a button, and Tab moves the focus.
    }
    returns {An empty string.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::button .t -text T -command {set ::t 1}; tui::pack .t; tui::send {Tab Return}; set ::t} {1}
    error {tui::send Control-} {bad keysym "Control-"} {TK EVENT}
}
