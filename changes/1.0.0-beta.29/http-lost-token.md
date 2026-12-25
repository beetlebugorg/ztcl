- **`unset` of an `http` token in a callback frees its socket.** After an `unset` in `-progress` or `-handler`, or between two events, the request kept the turn of its persistent socket, so each later request to that host waited until its `-timeout`. The socket of the lost request now closes, and the next request opens a new one.
<!-- area: Modules -->
