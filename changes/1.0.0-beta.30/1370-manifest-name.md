- **`ztcl build` stops at a file of the project with the name `.ztcl/manifest`** (#1370). The program has its manifest at that name. Before, the build gave status 0 and a program that did not start: "the payload is not a valid zip archive". `ztcl run` gives the same error as the build.
<!-- area: Tools -->
