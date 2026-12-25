# Packaging

This folder is how ztcl reaches package managers: Homebrew on macOS and Linux, Scoop and winget on Windows, and Arch Linux. It also has the C headers that go into libztcl, the library that replaces libtcl.

## How it works

The workflow of a release makes a draft, and publishes it after the owner has signed and approved it. For Homebrew:

1. The workflow `release.yml` builds the archives of a new version, and the owner signs them (`tools/release/sign.tcl`).
2. The owner starts the workflow `update.yml` of the separate repository `beetlebugorg/homebrew-tap`. It checks the signature.
3. It computes the SHA-256 of each archive and fills its template of the formula. Words such as `@VERSION@` are the gaps.
4. The result goes into the tap. After that, `brew install` finds the new version.

`homebrew/tap.tcl` and `homebrew/ztcl.rb.in` do steps 3 and 4 by hand. The winget manifests are an artifact of the release run, and no job writes a Scoop bucket. The Arch package is different: `arch/ztcl-git/PKGBUILD` builds the newest source on the machine of the user.

## Where to look

| To change | Open |
|---|---|
| The Homebrew formula | `templates/ztcl.rb.in` of `beetlebugorg/homebrew-tap` |
| The Scoop package | `scoop/ztcl.json.in` |
| The winget texts and the installer | The three `.yaml.in` files in `winget/` |
| The Arch package | `arch/ztcl-git/PKGBUILD`, and `.SRCINFO` with the same facts |
| When a release is published | `../tools/release/publish.tcl` ([Release process](../docs/dev/release.md)) |
| The npm package | `../npm/`; it is not in this folder |

## What to watch out for

- Edit the `.in` templates. The finished files are in the other repositories, and the next release replaces them.
- A new `@WORD@` in a template needs its value in the `.tcl` script beside it.
- The release runs the scripts with a plain `tclsh`, so they must not use commands of ztcl. They call `sha256sum`.
- The headers in `libztcl/include/` (Tcl 8.6) and `libztcl/include9.1/` (Tcl 9.1) are exact copies from Tcl. Do not edit or format them. Programs that use the C API compile against them.
- The package of ztcl that ztk fetches includes `libztcl/` (`build.zig.zon`).

## How to test it

No test publishes a package. You can run a script by hand on a folder with the archives of a release and look at the result:

```sh
tclsh packaging/scoop/bucket.tcl VERSION DIST_FOLDER OUT_FOLDER
```

`./dev check run libztcl` builds C programs with the installed headers.

## Read more

- [Install ztcl](../docs/install.md): what a user types
- [Releases](../docs/dev/release.md): the steps, the tokens, and the other repositories
- [libztcl](../docs/libztcl.md): the library and its headers
