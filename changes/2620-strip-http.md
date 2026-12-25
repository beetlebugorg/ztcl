<!-- area: Fixes -->
- **Fix `http` in a program of `ztcl build --strip`** (#2620): the scan did not read the scripts of the packages, so it left out `fileevent` and other commands that `http` needs, and each request failed.
