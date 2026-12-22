- **`http` limits the headers of a reply.** A header line has at most 65,536 bytes, and all headers of one request have at most 1 MiB, with those of 1xx replies. Over a limit, the request ends with the error `header too large`. Before, a server that sent headers with no end filled the memory.
<!-- area: Modules -->
