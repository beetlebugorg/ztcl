<!-- area: Speed -->
- **Speed up `file mkdir` in a deep folder with `--root`** (#2649): it looks at the parent of the new folder first, and no more at each folder above it. A chain of 300 folders with a file in each took 283 ms, and now 39 ms.
