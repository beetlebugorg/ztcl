- **A D-Bus message goes out after a read that used up its deadline** (#2399): a write of the D-Bus client of Linux first tries to send, and waits only when the socket is full. A reply right after a read at the end of its time limit failed with a timeout before.
<!-- area: Platforms -->
