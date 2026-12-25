- **`http` does not give the status `ok` for a reply that ends too soon.** As in Tcl, a body shorter than its `Content-Length` and a cut header give `eof`, and a chunked body with no last chunk gives `error`. Each one gave the status `ok`, so a script took a part of a download as the whole file.
<!-- area: Modules -->
