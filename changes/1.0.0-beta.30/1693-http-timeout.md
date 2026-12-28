<!-- area: Fixes -->
- **`http::geturl -timeout` ends a reply that a server sends with no pause.** The client read such a reply in one loop and never came back to the event loop, so the timer could not run: a request with `-timeout 300` to a server that sent small chunks for 8 seconds ended after 8 seconds. The loops of the header and of the chunks now look at the time too.
