- **aot-check passes again.** It compared the `.at` files of `--jit-dump`, which hold the address of the code and differ in each run, so each script failed. It now compares only the code (#40).
<!-- area: Tools -->
