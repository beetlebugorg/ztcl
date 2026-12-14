- **Fixed:** A `fileevent readable` fires again after `chan configure -translation` while a partial character waits in the input, and `fcopy` sends its output before each read, as Tcl does (#2383). Before, io-39.17 and io-53.12.1 of the Tcl suite waited for ever.
<!-- area: Compatibility -->
