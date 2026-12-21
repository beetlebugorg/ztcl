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

## The gate: the owner's signature

The signature of the owner is the one thing that lets a release out. The
trigger of each publish step is open, and each step checks the signature.

1. The owner runs `tools/release-sign.tcl VERSION` on their own machine. It
   downloads `SHA256SUMS` of the draft release, checks each file of the
   draft against it, asks for the Ed25519 key (from a password manager or a
   hardware key), and uploads `SHA256SUMS.sig`. `SHA256SUMS` names each
   file of the release, the manifest of the runtimes with it, so one
   signature covers the release. The manifest keeps its own signature too,
   which a device checks offline.
2. Each publish step checks `SHA256SUMS.sig` against the public key of the
   owner (the key of the runtimes of ztk and ztcl, also committed in the tap),
   and each file against `SHA256SUMS`, and stops on a mismatch:
   - the publish of the draft release;
   - the update of the Homebrew tap: a workflow of the tap repository,
     started by hand (`gh workflow run update.yml -R
     beetlebugorg/homebrew-tap -f repo=ztcl -f tag=vVERSION`), with the
     `GITHUB_TOKEN` of the tap.

Anyone with access to a workflow can start a publish step, an agent too;
only a release that the owner signed goes out. A GitHub Environment with the
owner as the one required reviewer can also hold each publish job until the
owner approves it, as a second lock.
