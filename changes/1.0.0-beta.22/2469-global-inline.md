- **`global` with literal names runs inline in a proc** (#2469): each name links its slot to the global variable with no qualified name and no search of the frame. Queens of Are We Fast Yet runs 3.7 times as fast, Storage 2.0 times, Permute 1.9 times, and Towers 1.2 times.

| AWFY, x86 box | main ms | new ms | main instr | new instr | main instr, no JIT | new instr, no JIT |
|---|---|---|---|---|---|---|
| queens 1000 | 5177 | 1414 | 68.9e9 | 19.3e9 | 75.0e9 | 24.8e9 |
| storage 1000 | 3151 | 1593 | 29.3e9 | 14.5e9 | 34.1e9 | 17.7e9 |
| permute 1000 | 3193 | 1715 | 43.2e9 | 22.6e9 | 49.9e9 | 29.4e9 |
| towers 300 | 2810 | 2265 | 31.3e9 | 23.9e9 | 33.5e9 | 25.8e9 |
<!-- area: JIT -->
