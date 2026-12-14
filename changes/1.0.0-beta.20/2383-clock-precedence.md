- **`clock scan` of Tcl 9.1 ranks the groups of fields:** a Julian day wins over the other fields, a month and a day win over a day of the year, and those win over a weekday, in any order of the format. A day of the week must match the day of `%s` (#2383).
<!-- area: Compatibility -->
