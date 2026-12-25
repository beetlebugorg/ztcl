- **`http::geturl -command` runs its command after a refused connection.** In an interpreter with no error before it, the end of a failed request raised `can't read "errorInfo"`, so the command did not run and the socket stayed open. A request with no `-command` gave that text in place of its own error.
<!-- area: Modules -->
