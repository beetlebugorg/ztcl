<!-- area: Compatibility -->
- **A `flush` ends when the handler of the channel writes to its own channel.** The new bytes wait for the next flush, as in Tcl. Before, the flush wrote them too, and it never ended when the handler wrote in each call.
