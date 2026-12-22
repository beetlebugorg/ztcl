- **`ztcl::pdf display` reads a font with an accented glyph that names itself**: the `seac` of a Type 1 or CFF glyph had no depth limit, so such a font crashed the host. The glyph now has no outline.
<!-- area: Modules -->
