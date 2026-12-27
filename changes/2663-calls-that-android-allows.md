<!-- area: Platforms -->
- **Fix an app that ends on x86_64 Android at its first `open` or `poll`** (#2663). Android allows an app only the system calls of its C library, and ztcl made the old forms of `open`, `poll`, `access`, `readlink`, `dup2`, `fork`, and `rmdir` there. It now makes the forms that every Linux has. The Android emulator of a PC and Chromebooks had it; arm64 phones did not.
