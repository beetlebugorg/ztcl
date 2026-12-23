# Release process

## Versions

| Tag | GitHub release | Homebrew tap |
|---|---|---|
| `vX.Y.Z` | Release, marked as the latest | Updated |
| `vX.Y.Z-beta` | Release, marked as the latest | Updated |
| `vX.Y.Z-alpha` | Release, marked as the latest | Updated |

## Steps

To keep main for the release while it is made, add the line `VERSION NAME SINCE` to `tools/release-window.txt` on main (SINCE in UTC, such as 2026-12-23T10:00:00Z). The lander then lands only branches named `land/release-*`, or those of the glob patterns after SINCE on the line, and gives the others a reason with the release, the name, and the time. Main opens again when the release is published, and at the latest a day after SINCE. To open main early, when a release is given up, remove the line on a branch named `land/release-...`: in the window only such a branch lands. The repair `land/fix-*` of a red main lands in the window too, as at any time.

1. Run `zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl --release VERSION` to copy the entries of `changes/` into `CHANGELOG.md` and move their files into `changes/VERSION/`, then name the section and give it a summary. Update the version in `build.zig.zon`. Update the two version lines of `docs/site/index.html` (the facts line and "Beta:") to the same version.
2. Run the tests, the suite, and the wasm build.
3. Run a dry run of the release on the commit of the release, after it lands on main: `gh workflow run release.yml --ref main -f tag=main -f dry_run=true`. It builds each file of the release on each target, with the checks of the release, and publishes nothing. Tag only when it passes. The release of 1.0.0-beta.19 stopped twice on checks of the release workflow that a tag runs first: the DLLs of `ztcl.exe` (`ci/windows-imports.txt`) and the count of the files of a release. The dry run also checks the size of each file against `ci/bloat.txt` (`tools/bloat.tcl`). On a Linux machine with `perf`, run `tclsh tools/bloat.tcl start release FILE` on the x86-64 `ztcl` program of its artifact `dist`: the CI runners have no counter of instructions.
4. Run `tclsh tools/release/tag.tcl VERSION` in a clean checkout of main. It pushes the tag, and `.github/workflows/release.yml` runs. The commit of the tag is on top of main and adds the Go and Rust files of the bindings and `include/ztcl.h`, which are not in git on main: a program that gets the Go module or the Rust crate from the repository reads the tree of the tag. Clean up the milestone of VERSION at once: move each open issue to the next version, and close the milestone (`gh api -X PATCH repos/{owner}/{repo}/milestones/N --raw-field state=closed`). The lander names the oldest open milestone in "ships in", so a milestone that stays open gives wrong versions.
5. When the release is published, set `ZTCL_VERSION` of `.github/workflows/docs.yml` to it, in a land of its own. The Docs run of a land downloads that release, so the change cannot go in before the release exists.

The workflow builds `ztcl` for Linux (x86_64, aarch64), macOS (x86_64, aarch64), and Windows (x86_64), and the WebAssembly library. It publishes the archives and `SHA256SUMS`, then writes `Formula/ztcl.rb` in `beetlebugorg/homebrew-tap`.

The jobs run at the same time: the tests, one job for each target of the `ztcl` program, one for each kit of libztcl, and one for the wasm library. A check of the Linux `ztcl` program reads its archive: a script, `ztcl compile --wasm`, `ztcl build --aot`, and `ztcl::vm image fetch`. The job Release needs each of them, so a failure in one stops the release. It also checks that it has the 16 archives: 5 of the `ztcl` program, 2 with the debug files of the Linux programs, 6 kits of libztcl (Tcl 9.1 and Tcl 8.6 for each of 3 targets), 2 with the debug files of the Linux kits, and the wasm library.

A dry run builds and checks each archive with no publish: no release, no tap, no bucket, and no manifests. Start it by hand with the tag of a release:

```sh
gh workflow run release.yml -f tag=v1.0.0-beta.6 -f dry_run=true
```

The run keeps the archives and `SHA256SUMS` as the artifact `dist`.

## The debug files

`tools/release/strip.tcl` moves the debug data of each Linux program into `ztcl.debug`, about 70 MB, which goes in the archive `ztcl-VERSION-TARGET.symbols.tar.gz`. The program of the archive, the runtime of the target, and each program of `ztcl build` then have no debug data. The section `.gnu_debuglink` of the program has the name and the CRC of `ztcl.debug`, so gdb and the crash report of the program use the file when it is next to the program ([A crash of ztcl](../debugging.md#a-crash-of-ztcl)). `tests/release-strip.tcl PROGRAM DEBUG-FILE` checks the two files: the job "Check the Linux runner" runs it on x86-64.

The libraries `libtcl9.1.so` and `libtcl8.6.so` of the Linux kits go through the same tool, and `libztcl-VERSION-TARGET.symbols.tar.gz` and `libztcl8.6-VERSION-TARGET.symbols.tar.gz` have their debug files. The tool fails when a section that the loader maps changes, so the dynamic symbol table stays whole. `tests/release-strip-lib.tcl` compares `nm -D` before and after, and loads a C extension on the stripped library. `libztcl-embed.a` keeps its debug data: an embedder links it, and can debug into it.

The programs of macOS and Windows have no debug data in their archives, and a release has no debug file for them.

## Secrets

`HOMEBREW_TAP_TOKEN` is a token with write access to `beetlebugorg/homebrew-tap`. Without the secret, the workflow prints a warning, the release stays, and the tap keeps its version.

`SCOOP_BUCKET_TOKEN` is a token with write access to `beetlebugorg/scoop-bucket`. The job "Scoop bucket" writes `bucket/ztcl.json` there with `packaging/scoop/bucket.tcl`. Without the secret, the workflow prints a warning, the release stays, and the bucket keeps its version. The repository `beetlebugorg/scoop-bucket` does not exist yet: a person makes it and adds the secret. Then `scoop bucket add beetlebugorg https://github.com/beetlebugorg/scoop-bucket` and `scoop install ztcl` install the Windows program. `docs/install.md` gets these lines when the bucket has its first manifest.

## winget

The job "winget manifests" writes the three manifests of the release with `packaging/winget/manifests.tcl` and keeps them as the artifact `winget-manifests` of the run. The package identifier is `beetlebugorg.ztcl`, and the installer is the `.zip` of the release with `ztcl.exe` as a portable program. No job sends the manifests: a pull request to `microsoft/winget-pkgs` comes from a fork of a GitHub account. A person does these steps for a release:

1. Download the artifact `winget-manifests` of the release run.
2. Run `winget validate --manifest manifests\b\beetlebugorg\ztcl\VERSION` on Windows.
3. Copy the folder `manifests/b/beetlebugorg/ztcl/VERSION` into a fork of `microsoft/winget-pkgs` and open a pull request.

After the first pull request merges, `winget install beetlebugorg.ztcl` installs the program.

## Repository settings

The proposed description and topics are in [`.github/repo.md`](../../.github/repo.md).
