# The command reference: tui::bind. The format is in
# docs/dev/reference-format.md.

command tui::bind {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::bind TAG ?SEQUENCE? ?SCRIPT?}
    summary {Binds a script to an event of a widget, of a class, of the toplevel, or of all.}
    description {
        An event goes to the bindings of its tags in the order of Tk: the path of the widget, its class (`Button`, `Label`, or `Frame`), the toplevel `.`, and `all`. A sequence is `<Key>`, `<Key-x>`, `<x>`, `<Return>`, `<Control-c>`, `<Shift-Tab>`, or `<Button-1>`. The script gets `%W`, `%K`, `%A`, `%x`, and `%y`, and `break` stops the tags after it. An empty SCRIPT removes the binding, and a SCRIPT with `+` at the start adds to it.
    }
    returns {The scripts of the tag, the script of the sequence, or an empty string.}
    page modules/tui/
    see {tui::label tui::button}
    example {tui::label .k; tui::bind all <Key-q> {set ::q yes}; tui::send q; set ::q} {yes}
    example {tui::bind all} {<Key-q>}
    error {tui::bind all <Nope {}} {bad event type or keysym "<Nope"} {TK EVENT}
}
