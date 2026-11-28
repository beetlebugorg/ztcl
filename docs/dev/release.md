# Release process

## Versions

| Tag | GitHub release | Homebrew tap |
|---|---|---|
| `vX.Y.Z` | Release | Updated |
| `vX.Y.Z-beta` | Prerelease | Updated |
| `vX.Y.Z-alpha` | Prerelease | Updated |

## Steps

1. Update `CHANGELOG.md` and the version in `build.zig.zon`.
2. Run the tests, the suite, and the wasm build.
3. Push a tag. `.github/workflows/release.yml` runs.

The workflow builds `ztcl` for Linux (x86_64, aarch64), macOS (x86_64, aarch64), and Windows (x86_64), and the WebAssembly library. It publishes the archives and `SHA256SUMS`, then writes `Formula/ztcl.rb` in `beetlebugorg/homebrew-tap`.

## Secrets

`HOMEBREW_TAP_TOKEN` is a token with write access to `beetlebugorg/homebrew-tap`. Without the secret, the workflow prints a warning, the release stays, and the tap keeps its version.

`SCOOP_BUCKET_TOKEN` is a token with write access to `beetlebugorg/scoop-bucket`. The job "Scoop bucket" writes `bucket/ztcl.json` there with `packaging/scoop/bucket.sh`. Without the secret, the workflow prints a warning, the release stays, and the bucket keeps its version. The repository `beetlebugorg/scoop-bucket` does not exist yet: a person makes it and adds the secret. Then `scoop bucket add beetlebugorg https://github.com/beetlebugorg/scoop-bucket` and `scoop install ztcl` install the Windows program. `docs/install.md` gets these lines when the bucket has its first manifest.

## winget

The job "winget manifests" writes the three manifests of the release with `packaging/winget/manifests.sh` and keeps them as the artifact `winget-manifests` of the run. The package identifier is `beetlebugorg.ztcl`, and the installer is the `.zip` of the release with `ztcl.exe` as a portable program. No job sends the manifests: a pull request to `microsoft/winget-pkgs` comes from a fork of a GitHub account. A person does these steps for a release:

1. Download the artifact `winget-manifests` of the release run.
2. Run `winget validate --manifest manifests\b\beetlebugorg\ztcl\VERSION` on Windows.
3. Copy the folder `manifests/b/beetlebugorg/ztcl/VERSION` into a fork of `microsoft/winget-pkgs` and open a pull request.

After the first pull request merges, `winget install beetlebugorg.ztcl` installs the program.

## Repository settings

The proposed description and topics are in [`.github/repo.md`](../../.github/repo.md).
