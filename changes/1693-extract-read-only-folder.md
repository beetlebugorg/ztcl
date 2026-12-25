<!-- area: Fixes -->
- **Fix `ztcl::fetch extract` on macOS for an empty folder that its owner cannot write into** (#1693): it failed with "permission denied", as macOS renames no such folder. It sets the mode after the rename now.
