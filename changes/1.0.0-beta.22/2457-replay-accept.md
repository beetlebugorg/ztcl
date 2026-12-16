- **`ztcl debug --replay` replays the connections of a server** (#2457): the tape keeps each connection that a server socket accepted, with the address and port of its peer, so a replay runs the accept command and the handlers of the connection with no client, and ends as the recorded run did.
<!-- area: Debugging -->
