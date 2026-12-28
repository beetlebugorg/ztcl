<!-- area: Platforms -->
- **On Windows, `glob -directory` of a folder that ends in `\` gives no second separator** (#2612). `glob -dir {C:\} Windows` gives `C:\Windows` in place of `C:\/Windows`, as in Tcl.
