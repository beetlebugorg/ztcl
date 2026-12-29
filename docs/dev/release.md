# Release process

## Versions

| Tag | GitHub release | Homebrew tap |
|---|---|---|
| `vX.Y.Z` | Draft, then the latest release after the owner signs and approves it | Updated by the owner |
| `vX.Y.Z-beta` | Draft, then the latest release after the owner signs and approves it | Updated by the owner |
| `vX.Y.Z-alpha` | Draft, then the latest release after the owner signs and approves it | Updated by the owner |

## Steps

To keep main for the release while it is made, add the line `VERSION NAME SINCE` to `tools/release-window.txt` on main (SINCE in UTC, such as 2026-12-23T10:00:00Z). The lander then lands only branches named `land/release-*`, or those of the glob patterns after SINCE on the line, and gives the others a reason with the release, the name, and the time. Main opens again when the release is published, and at the latest a day after SINCE. To open main early, when a release is given up, remove the line on a branch named `land/release-...`: in the window only such a branch lands. The repair `land/fix-*` of a red main lands in the window too, as at any time.

1. Run `zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl --release VERSION` to copy the entries of `changes/` into `CHANGELOG.md` and move their files into `changes/VERSION/`, then name the section and give it a summary. Update the version in `build.zig.zon`. Update the two version lines of `docs/site/index.html` (the facts line and "Beta:") to the same version.
2. Run the tests, the suite, and the wasm build.
3. Run a dry run of the release on the commit of the release, after it lands on main: `gh workflow run release.yml --ref main -f tag=main -f dry_run=true`. It builds each file of the release on each target, with the checks of the release, and publishes nothing. Tag only when it passes. The release of 1.0.0-beta.19 stopped twice on checks of the release workflow that a tag runs first: the DLLs of `ztcl.exe` (`ci/windows-imports.txt`) and the count of the files of a release. The dry run also checks the size of each file against `ci/bloat.txt` (`tools/bloat.tcl`). On a Linux machine with `perf`, run `tclsh tools/bloat.tcl start release FILE` on the x86-64 `ztcl` program of its artifact `dist`: the CI runners have no counter of instructions.

   The pages of the suites come from the same commit (ztcl#2610). Run `gh workflow run suite-pages.yml --ref main -f ref=COMMIT`: the suites run on Linux, macOS, and Windows, and the job "The pages" keeps the artifact `suite-pages`. Download it with `gh run download RUN -n suite-pages -D pages`, and in a checkout of COMMIT run `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/suite/pages-artifact.tcl pages`. The script stops when the run is of another commit, or when a file of the artifact is no page of the suites, and else unpacks the pages into the tree. Read `git diff docs/site/index.html` before the commit: it is the front page of the site, and only numbers of the suites may change there. Commit them on a branch `land/release-...`. Then `./dev suite pages -check` passes.
4. Run `tclsh tools/release/tag.tcl VERSION` in a clean checkout of main. It pushes the tag, and `.github/workflows/release.yml` runs and makes a draft release. The commit of the tag is on top of main and adds the Go and Rust files of the bindings and `include/ztcl.h`, which are not in git on main: a program that gets the Go module or the Rust crate from the repository reads the tree of the tag. Clean up the milestone of VERSION at once: move each open issue to the next version, and close the milestone (`gh api -X PATCH repos/{owner}/{repo}/milestones/N --raw-field state=closed`). The lander names the oldest open milestone in "ships in", so a milestone that stays open gives wrong versions.
5. When the draft is complete, the run waits and GitHub sends the owner a mail. The owner signs the draft on their own machine with `tclsh tools/release/sign.tcl VERSION` (first with `--dry`), then opens the run, and selects "Review deployments" and "Approve" ([The gate](#the-gate-the-signature-and-the-approval-of-the-owner)). The run publishes the release.
6. The owner starts the update of the Homebrew tap: `gh workflow run update.yml -R beetlebugorg/homebrew-tap -f repo=ztcl -f tag=vVERSION`.
7. When the release is published, set `ZTCL_VERSION` of `.github/workflows/docs.yml` to it, in a land of its own. The Docs run of a land downloads that release, so the change cannot go in before the release exists.

The workflow builds `ztcl` for Linux (x86_64, aarch64), macOS (x86_64, aarch64), and Windows (x86_64), and the WebAssembly library. It makes a draft release of the archives, the runtimes, and `SHA256SUMS`. Then it waits for the owner. It has no signing key and no token for another repository. Its jobs use no Zig cache of another run, so the files come from the source of the tag alone.

The jobs run at the same time: the tests, one job for each target of the `ztcl` program, one for each kit of libztcl, and one for the wasm library. A check of the Linux `ztcl` program reads its archive: a script, `ztcl compile --wasm`, `ztcl build --aot`, and `ztcl::vm image fetch`. The job Release needs each of them, so a failure in one stops the release. It also checks that it has the 32 files. 16 of them are archives: 5 of the `ztcl` program, 2 with the debug files of the Linux programs, 6 kits of libztcl (Tcl 9.1 and Tcl 8.6 for each of 3 targets), 2 with the debug files of the Linux kits, and the wasm library. The other 16 are 5 runtimes, 5 SDKs, 5 speech SDKs, and the manifest of the runtimes.

A dry run builds and checks each archive and makes no draft release and no manifests of winget. Start it by hand with the tag of a release:

```sh
gh workflow run release.yml -f tag=v1.0.0-beta.6 -f dry_run=true
```

The run keeps the archives and `SHA256SUMS` as the artifact `dist`.

## The debug files

`tools/release/strip.tcl` moves the debug data of each Linux program into `ztcl.debug`, about 70 MB, which goes in the archive `ztcl-VERSION-TARGET.symbols.tar.gz`. The program of the archive, the runtime of the target, and each program of `ztcl build` then have no debug data. The section `.gnu_debuglink` of the program has the name and the CRC of `ztcl.debug`, so gdb and the crash report of the program use the file when it is next to the program ([A crash of ztcl](../debugging.md#a-crash-of-ztcl)). `tests/release-strip.tcl PROGRAM DEBUG-FILE` checks the two files: the job "Check the Linux runner" runs it on x86-64.

The libraries `libtcl9.1.so` and `libtcl8.6.so` of the Linux kits go through the same tool, and `libztcl-VERSION-TARGET.symbols.tar.gz` and `libztcl8.6-VERSION-TARGET.symbols.tar.gz` have their debug files. The tool fails when a section that the loader maps changes, so the dynamic symbol table stays whole. `tests/release-strip-lib.tcl` compares `nm -D` before and after, and loads a C extension on the stripped library. `libztcl-embed.a` keeps its debug data: an embedder links it, and can debug into it.

The programs of macOS and Windows have no debug data in their archives, and a release has no debug file for them.

## The gate: the signature and the approval of the owner

A release is public only after the owner signs it with the Ed25519 key and approves the run. The approval holds a mistake back. The signature is the proof that a program with the GitHub login of the owner cannot make. The public key is `src/cli/runtime-key.txt`, the same key as in ztk, and the tap has a copy in `keys/release.pub`. The secret key is with the owner.

1. The tag starts `release.yml`. The job `draft` makes a draft release. The manifest `ztcl-runtimes-VERSION.json` has no signature yet. A second run for the same tag replaces the files of the draft. It stops with an error when the release is public.
2. The job `publish` waits for the approval of the environment `release`, up to 30 days.
3. The owner runs `tclsh tools/release/sign.tcl VERSION`. `--key-cmd CMD` reads the key from the output of a command, such as a password manager. With no option, the tool asks for the key on the terminal with the echo off. The tool does these steps:
   - It downloads the draft and checks that the commit of the tag is a commit of main plus the files that `zig build bindgen` makes.
   - It checks the build attestation of GitHub for each file: `release.yml` made it at the commit of the tag. Only the run that the push of the tag starts has the right attestation.
   - It checks each file against `SHA256SUMS`, and signs `SHA256SUMS` and the manifest with `tools/release/sign-file.zig`. The key goes to that program on its standard input and is never in a file.
   - It checks the new signatures against the public key, uploads `SHA256SUMS.sig` and `ztcl-runtimes-VERSION.json.sig`, and compares the files of the draft and the tag with what it signed.
   - It prints the address of the run. It publishes nothing.

   `--dry` does all of it but the upload.
4. The owner approves the run. The job `publish` runs `tools/release/publish.tcl`. It downloads the draft, checks the attestation of each file, both signatures, and `SHA256SUMS`, and publishes the draft as the latest release. It compares the files and the tag again before and after the publish. After a difference, the release is a draft again. When the owner approves before the signature is there, the job stops. Then sign, and select "Re-run failed jobs": the run waits for the approval again.
5. The job `npm` starts `npm.yml` with the tag. GitHub starts no workflow by itself for a release that a run publishes. `npm.yml` runs `tools/release/verify.zig` on the files of the release before it builds the package and before `npm stage publish`. `gh workflow run npm.yml --ref main -f tag=vVERSION` stages the package of a signed release again.
6. The owner starts `update.yml` of `beetlebugorg/homebrew-tap` (step 6 above). It checks the signature with the key of the tap, then writes `Formula/ztcl.rb` with the `GITHUB_TOKEN` of the tap.

The environment `release` (Settings, Environments) needs the owner as a required reviewer and allows only the tags `v*`. The job `publish` reads the rules of the environment first and stops when there is no required reviewer.

`tests/release-gate.sh` tests the signer, the verifier, `tools/release/sign.tcl`, `tools/release/publish.tcl`, and the step that makes the draft, with a fake `gh`. It tests the draft of a guest image too, and that no workflow names a signing key.

## Secrets

`release.yml` and `npm.yml` need no secret. `HOMEBREW_TAP_TOKEN` and `SCOOP_BUCKET_TOKEN` have no use in this repository. `NPM_TOKEN` is used only when it is set: npm trusted publishing (OIDC) needs no token.

No workflow has a signing key. The guest image goes the same way as a release: a draft, the signature of the owner, and the approval ([The guest image](vm-image.md#a-release-of-the-image)). The secret `ZTK_RUNTIME_SIGNING_KEY` has no use in this repository.

## Scoop

No job writes the Scoop bucket (`beetlebugorg/scoop-bucket`), and the repository does not exist yet. A workflow of the bucket can read the signed release and write `bucket/ztcl.json` with `packaging/scoop/bucket.tcl` and its own `GITHUB_TOKEN`, as the tap does.

## winget

The job "winget manifests" writes the three manifests of the release with `packaging/winget/manifests.tcl` and keeps them as the artifact `winget-manifests` of the run. The package identifier is `beetlebugorg.ztcl`, and the installer is the `.zip` of the release with `ztcl.exe` as a portable program. No job sends the manifests: a pull request to `microsoft/winget-pkgs` comes from a fork of a GitHub account. A person does these steps for a release:

1. Download the artifact `winget-manifests` of the release run.
2. Run `winget validate --manifest manifests\b\beetlebugorg\ztcl\VERSION` on Windows.
3. Copy the folder `manifests/b/beetlebugorg/ztcl/VERSION` into a fork of `microsoft/winget-pkgs` and open a pull request.

After the first pull request merges, `winget install beetlebugorg.ztcl` installs the program.

## Repository settings

The proposed description and topics are in [`.github/repo.md`](../../.github/repo.md).
