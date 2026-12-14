- **Fixed:** The error trace of a division by zero and of zero to a negative power starts with "invoked from within", as in Tcl. With `--tcl 9.1`, an error of `interp eval` names the line of the script, as `("interp eval" body line 3)`.
<!-- area: Compatibility -->
