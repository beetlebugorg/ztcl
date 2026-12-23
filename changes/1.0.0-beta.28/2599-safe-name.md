<!-- area: Core -->
- **A safe interpreter can have `::` in its name** (#2599), such as `safe::interpCreate foo::bar`. Its state is now in the variable that Tcl uses, `::safe::Sfoo@Nbar`, and not in a namespace that does not exist.
