- **A store of finished builds of main.** Main check keeps the programs of each commit of main as an artifact named by the platform and the hash of the build inputs, and `./dev store fetch` puts the build of HEAD into zig-out/bin in place of a compile. `./dev check plan` gives the hash on Windows too, where the list of the inputs was longer than a command line.
<!-- notes: no -->
