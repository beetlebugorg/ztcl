- **`vwait -extended` gives the events in the order that they came (#2380):** two variables set in one pass of the event loop came in the order of the arguments. With no `-all`, the result has each variable of the pass that ends the wait, as in Tcl 9.1.
<!-- area: Core -->
