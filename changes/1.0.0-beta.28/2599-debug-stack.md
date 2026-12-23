<!-- area: Tools -->
- **Debug builds** (#2599): a Debug build of `ztcl` on a busy Linux or macOS machine no longer stops a script at a few hundred nested calls. The program now sets the size of its stack before the thread of the script starts. Release builds had no such fault.
