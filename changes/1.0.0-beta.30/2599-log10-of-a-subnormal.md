<!-- area: Compatibility -->
- **Fix `log10` of a number below the smallest normal one** (#2599). `expr {log10(1e-310)}` gave -309.9999999626766 and gives -310.0 now.
