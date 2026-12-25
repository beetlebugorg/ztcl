- **`http::reset` works in the callbacks of `http::geturl`.** A reset in `-progress` closed the socket, and the request then read from it: a request with no `-command` failed with `can not find channel named "sock1"`, and with `-command` the status changed from `reset` to `error`.
<!-- area: Modules -->
