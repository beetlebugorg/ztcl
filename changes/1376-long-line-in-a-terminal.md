<!-- area: Tools -->
- **A line of many rows sends far less to the terminal** (#1376). The shell and `ztcl::lineedit` sent a line end for each row above a new row, so a paste of 100 KB in a narrow terminal was 40 MB of output. Each new row has one line end now.
