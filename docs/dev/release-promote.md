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
`release.yml` makes a draft release of the files of that green run,
checked against its `SHA256SUMS`. The owner signs and publishes it (below),
and the tap follows. The release builds nothing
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

## Secrets and the gate: the owner's signature

The release stores no secret in CI, and the signature of the owner is the
one thing that lets a release out. npm is not a part of the release of ztcl.

1. The tag makes a draft release of the files of the green run, with
   `SHA256SUMS` and the unsigned manifest of the runtimes, and stops.
2. The owner runs `tools/release/sign.tcl VERSION` on their own machine. It downloads
   `SHA256SUMS` of the draft and checks each file of the draft against it.
   It asks for the Ed25519 key (from a password manager or a hardware key),
   and signs two things: `SHA256SUMS`, as `SHA256SUMS.sig`, which covers
   each file of the release; and the manifest of the runtimes, which a
   device checks offline. It uploads both signatures and publishes the
   draft. The key is never stored in CI.
3. Each publish step after it checks `SHA256SUMS.sig` against the public
   key of the owner (the key of the runtimes of ztk and ztcl, also committed in the tap), and each file
   against `SHA256SUMS`, and stops on a mismatch:
   - the Homebrew tap: a workflow of the tap reads the newest
     release and writes the formula with the `GITHUB_TOKEN` of its own
     repository. It runs on a schedule, or at once by hand (`gh workflow
     run update.yml -R beetlebugorg/homebrew-tap -f repo=ztcl -f
     tag=vVERSION`). The release pushes nothing, so `HOMEBREW_TAP_TOKEN` goes away.

Anyone with access to a workflow can start a publish step, an agent too;
only a release that the owner signed goes out. A GitHub Environment with
the owner as the one required reviewer can also hold each publish job until
the owner approves it, as a second lock.
