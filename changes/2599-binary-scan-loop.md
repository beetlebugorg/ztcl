- **A loop of `binary scan` over one long string is fast in Tcl 9.1 mode** (#2599). Each `binary scan`, `binary encode`, and `encoding convertfrom` checked each character of a value that is not a byte array, so 10,000 scans of a string of 20,000 characters read 200,000,000 characters. The check now runs one time for a string.
<!-- area: Core -->
