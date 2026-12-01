# The command reference: tui::winfo. The format is in
# docs/dev/reference-format.md.

command tui::winfo {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::winfo OPTION PATH}
    summary {Gives a fact of a widget: its place, its children, or its class.}
    description {
        The options: `exists`, `children`, `class`, `parent`, `ismapped`, `geometry` (`WxH+X+Y` in cells), `width`, `height`, `x`, and `y`. The place comes from a layout at the call.
    }
    returns {The fact.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::configure -size {10 2}; tui::label .w -text Hi; tui::pack .w; tui::winfo geometry .w} {2x1+4+0}
    error {tui::winfo size .} {bad option "size": must be children, class, exists, geometry, height, ismapped, parent, width, x, or y} {TCL LOOKUP INDEX option size}
}
