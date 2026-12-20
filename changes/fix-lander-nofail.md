<!-- area: Tools -->
- **The lander stops a branch that makes a failing check worse, also for a check with no `FAIL` line:** a check such as `file-size` prints no `FAIL` line, so main kept no failure lines for it, and a branch that put a file further over its limit landed while main failed `file-size` too. The lines of its log now count as its failure lines.
