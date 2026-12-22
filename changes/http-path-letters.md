- **`http::geturl` allows a letter outside ASCII in the path of a URL**, as Tcl does. `http://host/café` gave the error "Illegal characters in URL path". Such a letter goes out as one byte of ISO 8859-1, or as `?` when it has no such byte. Before, a letter with no such byte was an error in Tcl 9.1 mode, also with `-strict 0`. `http::quoteString` gives the UTF-8 form.
<!-- area: Modules -->
