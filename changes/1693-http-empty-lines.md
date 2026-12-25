- **`http` counts the empty lines of a chunked body in the limit of the headers** (#1693). One empty line ends the data of each chunk. A server that sent more of them, with no end, kept the request busy: each other empty line now counts toward the limit of 1 MiB, and the request ends with the error `header too large`.
<!-- area: Modules -->
