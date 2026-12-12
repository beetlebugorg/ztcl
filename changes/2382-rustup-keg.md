- **The fix of `no-target` on macOS names the rustup of Homebrew** (#2382): Homebrew installs rustup keg-only, so the cargo of the formula `rust` comes first on PATH, and `rustup target add` does not change that cargo. When `/opt/homebrew/opt/rustup/bin/cargo` or `/usr/local/opt/rustup/bin/cargo` is present, the fix puts its folder first on PATH, then adds the target.
<!-- area: Tools -->
