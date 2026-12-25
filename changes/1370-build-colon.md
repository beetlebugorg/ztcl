- **`ztcl build` gives an error for a file name with a colon** (#1370). On Linux and macOS, a file such as `lib/a:b.txt` in a folder of the project stopped the build with a crash. The build now names the file. A program has no such file: Windows has no file name with a colon.
<!-- area: Tools -->
