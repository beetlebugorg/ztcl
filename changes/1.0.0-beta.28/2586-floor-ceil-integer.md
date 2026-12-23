- **`floor` and `ceil` of a large integer** round down and up, as in tclsh (#2586). Before, an integer that a double cannot hold gave the nearest double: `floor(10**320)` was `Inf`, and is now `1.7976931348623157e+308`.
<!-- area: Compatibility -->
