- **`ztcl::tls socket` and `ztcl::tls import` take `-timeout MS`:** a handshake with a peer that does not answer stops after MS milliseconds with the error `ZTCL TLS TIMEOUT` (#2458). Before, the handshake waited with no limit, so a STARTTLS client had no way to stop it.
<!-- area: Modules -->
