<!-- area: C API -->
`Tcl_GetEncodingNameFromEnvironment` and `Tcl_GetEncodingNameForUser`
read LC_ALL, LC_CTYPE, and LANG, as Tcl does, and no longer always
give utf-8.
