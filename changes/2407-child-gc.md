- **A second `Tcl_CreateChild` of libztcl works**: the collector could free the name of a child while its setup ran, so the call gave NULL (#2407).
<!-- area: Compatibility -->
