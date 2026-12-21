# Plan: a release promotes a tested build

This is the plan of ztk (`docs/dev/release-promote.md` of ztk) for the
release of ztcl. Its reason: a test that runs in another place or at
another time than the thing it tests finds a bug late, and someone else
finds it. On 2026-12-21 the Mac lander found four checks of `main` that
failed only on macOS (jit-diff, cext, wasi-component, doc-style), and a
Windows worker found a crash of the unit program that hid 929 tests. Each
test existed; none ran where the change broke it.

## The plan

**A daily release run.** Once a day, and on demand, the dry run of
`release.yml` runs on the newest commit of `main`: it builds each file of a release (the archives of each target, the
SDKs of libztcl, the wasm library, the runtime of `compile --wasm`) and
runs their checks (about 20 minutes, 113 minutes of runners). A green run keeps its files and `SHA256SUMS` as
artifacts for 2 days. The macOS and Windows hosts run the same set on the
same commit each day and report green or the failing lines.

**A release is a choice.** To release, pick the newest commit that is green
on each platform. `tools/release/tag.tcl VERSION` tags it, and
`release.yml` publishes the files of that green run, checked against its
`SHA256SUMS`: the GitHub release and the tap. The release builds nothing
and tests nothing. A tag never moves.

## What changes

- `release.yml`: a daily schedule runs the dry run on `main`, and it
  keeps the files of a green run. A tag takes the files of the green run of
  its commit in place of a new build.
- The macOS and Windows hosts run the daily set on the same commit.
- `docs/dev/release.md`: the steps become "pick a green commit, tag it",
  with a run on demand when the last green commit is too old.

The Go and Rust files of the bindings are on the commit of the tag, not on
`main`. The daily run generates them in the same way, and the release
checks the hash of each file.

## Secrets: only the signing key, and only on the owner's machine

As in the plan of ztk. npm is not a part of the release of ztcl. The
Homebrew tap pulls each new release with the `GITHUB_TOKEN` of its own
repository, so `HOMEBREW_TAP_TOKEN` goes away. The manifest of the runtimes
of `ztcl runtime` keeps its Ed25519 signature: the tag makes a draft release
with the unsigned manifest, and the owner signs and publishes it on their
own machine with `tools/release/sign.tcl VERSION`. CI never holds the key.
