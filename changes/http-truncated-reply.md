- **`http` gives the status `eof` for a reply that ends too soon**, as Tcl does. A body shorter than its `Content-Length`, a chunked body with no last chunk, and a cut header gave the status `ok`, so a script took a part of a download as the whole file.
<!-- area: Modules -->
