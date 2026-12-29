#!/bin/sh
# Tests the gate of a release: tools/release/sign-file.zig
# and tools/release/verify.zig, with keys of the test. A good release, a
# signature of another key, a changed file, a changed SHA256SUMS, a file that
# SHA256SUMS does not name, and a release with no signature. With a fake
# gh: tools/release/sign.tcl, its build attestations and the commit of the
# tag, tools/release/publish.tcl, and the step of release.yml that makes
# the draft. The same tools sign and publish the draft of a guest image
# (--image), and no workflow reads a signing key.
# Usage: tests/release-gate.sh
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ztcl-gate.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "ok $1"; }
bad() { echo "FAIL $1"; fail=1; }
sums() { if command -v sha256sum > /dev/null; then sha256sum -- *; else shasum -a 256 -- * | sed 's/  / /'; fi; }
zig build-exe tools/release/sign-file.zig -femit-bin="$tmp/sign" -fno-emit-h 2> /dev/null || zig build-exe tools/release/sign-file.zig -femit-bin="$tmp/sign"
zig build-exe tools/release/verify.zig -femit-bin="$tmp/verify"
pair=$("$tmp/sign" --keygen)
secret=$(echo "$pair" | sed -n 's/^secret key: //p')
public=$(echo "$pair" | sed -n 's/^public key: //p')
other=$("$tmp/sign" --keygen | sed -n 's/^secret key: //p')
echo "$public" > "$tmp/pub.txt"
verify() { "$tmp/verify" "$@" --key "$tmp/pub.txt" > "$tmp/out" 2>&1; }

mkrel() {
    rm -rf "$tmp/rel"; mkdir "$tmp/rel"
    printf 'one\n' > "$tmp/rel/ztcl-1.0.0-x.tar.gz"
    printf 'two\n' > "$tmp/rel/ztcl-1.0.0-y.zip"
    (cd "$tmp/rel" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
}

# The manifest of the runtimes with no key: no signature.
mkdir -p "$tmp/rt/x86_64-linux" "$tmp/dist"
printf 'rt\n' > "$tmp/rt/x86_64-linux/ztcl"
tclsh tools/release/runtimes.tcl pack 1.0.0 "$tmp/rt" "$tmp/dist" > /dev/null
if [ -f "$tmp/dist/ztcl-runtimes-1.0.0.json" ] && [ ! -e "$tmp/dist/ztcl-runtimes-1.0.0.json.sig" ]; then ok "manifest without a key"; else bad "manifest without a key"; fi
printf '%s\n' "$secret" | "$tmp/sign" "$tmp/dist/ztcl-runtimes-1.0.0.json" > /dev/null
if [ -f "$tmp/dist/ztcl-runtimes-1.0.0.json.sig" ]; then ok "sign-file writes the signature"; else bad "sign-file writes the signature"; fi

mkrel
verify "$tmp/rel" --unsigned && ok "hashes of a draft with no signature" || bad "hashes of a draft: $(cat "$tmp/out")"
verify "$tmp/rel" && bad "a release with no signature passes" || { grep -q "not signed" "$tmp/out" && ok "no signature fails"; } || bad "no signature: $(cat "$tmp/out")"
printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
verify "$tmp/rel" && ok "good signature" || bad "good signature: $(cat "$tmp/out")"
# The manifest signature and the .sig file do not need to be in SHA256SUMS.
printf '%s\n' "$other" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
verify "$tmp/rel" && bad "a signature of another key passes" || ok "bad signature (another key)"
printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
printf 'changed\n' > "$tmp/rel/ztcl-1.0.0-y.zip"
verify "$tmp/rel" && bad "a changed file passes" || { grep -q "ztcl-1.0.0-y.zip does not match" "$tmp/out" && ok "changed file"; } || bad "changed file: $(cat "$tmp/out")"
mkrel; printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
printf 'three\n' > "$tmp/rel/extra.tar.gz"
verify "$tmp/rel" && bad "an unnamed file passes" || { grep -q "extra.tar.gz is in" "$tmp/out" && ok "unnamed file"; } || bad "unnamed file: $(cat "$tmp/out")"
rm "$tmp/rel/extra.tar.gz"
printf '%064d  ztcl-1.0.0-z.zip\n' 0 >> "$tmp/rel/SHA256SUMS"
verify "$tmp/rel" && bad "a changed SHA256SUMS passes" || { grep -q "is not a signature" "$tmp/out" && ok "changed SHA256SUMS"; } || bad "changed SHA256SUMS: $(cat "$tmp/out")"
rm "$tmp/rel/ztcl-1.0.0-x.tar.gz"
mkrel; printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
rm "$tmp/rel/ztcl-1.0.0-x.tar.gz"
verify "$tmp/rel" && bad "a missing file passes" || ok "missing file"

# tools/release/sign.tcl with a fake gh: a folder is the draft release. The
# public key of the repository is the key of src/cli/runtime-key.txt, so
# the run uses a copy of the tree with the key of the test.
if command -v tclsh > /dev/null; then
    bin=$tmp/fakebin; mkdir "$bin"
    cat > "$bin/gh" <<'FAKE'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$1 $2" in
"release view")
    case "$*" in
    *"--json assets"*)
        # The files of the draft and the uploaded ones, with their sha256.
        # FAKE_SWAP names a file that has another digest at each look, and
        # FAKE_SWAP_AFTER one that has it after the publish. With
        # FAKE_DOWN, GitHub does not answer after the publish.
        if [ -n "$FAKE_DOWN" ] && grep -q -- "--draft=false" "$FAKE_LOG"; then echo "HTTP 502" >&2; exit 1; fi
        for f in "$FAKE_REL"/* "$FAKE_UP"/*; do
            [ -f "$f" ] || continue; n=$(basename "$f"); d=$( (sha256sum "$f" 2>/dev/null || shasum -a 256 "$f") | cut -d" " -f1)
            if [ "$n" = "$FAKE_SWAP" ] || { [ "$n" = "$FAKE_SWAP_AFTER" ] && grep -q -- "--draft=false" "$FAKE_LOG"; }; then d=0000; fi
            echo "$n sha256:$d"
        done ;;
    *) echo "$FAKE_DRAFT" ;;
    esac ;;
"release download")
    # A public image has only its manifest here: FAKE_LAST is the counter.
    if [ "$3" = vm-image-v3 ]; then while [ $# -gt 0 ]; do [ "$1" = -D ] && d=$2; shift; done; printf '{"format":1,"name":"ztcl-guest","version":"3","counter":%s,"min_ztcl":"0.1.0"}\n' "$FAKE_LAST" > "$d/manifest.json"; exit 0; fi
    while [ $# -gt 0 ]; do [ "$1" = -D ] && d=$2; shift; done; cp "$FAKE_REL"/* "$d"/ ;;
"release upload") shift 3; for f in "$@"; do case "$f" in -*) break ;; esac; cp "$f" "$FAKE_UP"/; done ;;
"release edit") ;;
"api repos/beetlebugorg/ztcl/releases?per_page=100") echo vm-image-v3 ;;
"api repos/beetlebugorg/ztcl/environments/$FAKE_ENV") [ "$FAKE_REVIEWERS" != error ] || { echo "HTTP 404" >&2; exit 1; }; echo "$FAKE_REVIEWERS" ;;
"api repos/beetlebugorg/ztcl/actions/workflows/$FAKE_WORKFLOW/runs?event=push&head_sha="*) echo https://github.com/beetlebugorg/ztcl/actions/runs/7 ;;
"api repos/beetlebugorg/ztcl/commits/tags/$FAKE_TAG")
    # The tag moves when a call of gh with the text FAKE_MOVE was made.
    if [ -n "$FAKE_MOVE" ] && grep -q -- "$FAKE_MOVE" "$FAKE_LOG"; then echo 2222222222222222222222222222222222222222; else echo "$FAKE_COMMIT"; fi ;;
"api repos/beetlebugorg/ztcl/compare/"*) c=${2#*compare/}; c=${c%...main}
    case " $FAKE_ONMAIN " in *" $c "*) echo ahead ;; *) echo diverged ;; esac ;;
"api repos/beetlebugorg/ztcl/git/commits/"*) git log -1 --format=%P "${2##*/}" 2>/dev/null ;;
"attestation verify")
    # A file named in FAKE_NOPROOF has no attestation; each check must
    # name the workflow, the tag, and the commit.
    case " $FAKE_NOPROOF " in *" $(basename "$3") "*) echo "no attestations found" >&2; exit 1 ;; esac
    case "$*" in *"--signer-workflow beetlebugorg/ztcl/.github/workflows/$FAKE_WORKFLOW --source-ref refs/tags/$FAKE_TAG --source-digest $FAKE_TAGGED --deny-self-hosted-runners"*) ;; *) echo "bad attestation check: $*" >&2; exit 1 ;; esac ;;
*) exit 1 ;;
esac
FAKE
    chmod +x "$bin/gh"
    mkdir -p "$tmp/tree/tools/release" "$tmp/tree/src/cli"
    cp tools/release/sign.tcl tools/release/publish.tcl tools/release/draft.tcl tools/release/sign-file.zig tools/release/verify.zig "$tmp/tree/tools/release/"
    echo "$public" > "$tmp/tree/src/cli/runtime-key.txt"
    rm -rf "$tmp/fake"; mkdir "$tmp/fake"
    cp "$tmp/dist/ztcl-runtime-1.0.0-x86_64-linux.gz" "$tmp/dist/ztcl-runtimes-1.0.0.json" "$tmp/fake/"
    (cd "$tmp/fake" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
    export FAKE_TAG=v1.0.0 FAKE_WORKFLOW=release.yml FAKE_ENV=release FAKE_LAST=6 FAKE_IMAGE=ok
    export FAKE_LOG=$tmp/gh.log FAKE_REL=$tmp/fake FAKE_NOPROOF=
    export FAKE_COMMIT=0123456789abcdef0123456789abcdef01234567 FAKE_TAGGED=0123456789abcdef0123456789abcdef01234567
    export FAKE_ONMAIN=0123456789abcdef0123456789abcdef01234567 REAL_ZIG="$(command -v zig)"
    # A fake zig: `zig build bindgen` writes one generated file, the verifier
    # of an image passes when FAKE_IMAGE is ok, and each other command goes
    # to zig.
    cat > "$bin/zig" <<'FAKE'
#!/bin/sh
if [ "$1 $2" = "build bindgen" ]; then
    mkdir -p include bindings/go/ztcl bindings/rust/ztcl/src && printf '// Code generated by tools/api-gen.zig. DO NOT EDIT.\npackage w\n' > include/ztcl.h && echo go > bindings/go/ztcl/ztcl.go && echo rs > bindings/rust/ztcl/src/lib.rs
elif [ "$1 $2" = "build vm-image-verify" ]; then
    [ -f "$4/manifest.json.sig" ] || exit 1
    echo "vm-image-verify" >> "$FAKE_LOG"; [ "$FAKE_IMAGE" = ok ]
else
    exec "$REAL_ZIG" "$@"
fi
FAKE
    chmod +x "$bin/zig"
    cp tools/release/bindings.tcl "$tmp/tree/tools/release/"
    # The tree is a git repository with main at the commit P. The tags are
    # made as tools/release/tag.tcl makes them, on top of P; T2 also
    # changes src/, and T3 has a line added to the generated file.
    mkdir -p "$tmp/tree/src" && echo 'const a = 1;' > "$tmp/tree/src/a.zig"
    printf 'include/\nbindings/\n' > "$tmp/tree/.gitignore"
    G() { git -C "$tmp/tree" -c user.name=t -c user.email=t@t "$@"; }
    G init -q && G add -A && G commit -q -m P && P=$(G rev-parse HEAD)
    tagged() {
        (cd "$tmp/tree" && PATH="$bin:$PATH" zig build bindgen && eval "$1") > /dev/null
        G add -f include bindings > /dev/null && G commit -q -am tag && G rev-parse HEAD
        G checkout -q --detach "$P" && G clean -qfdx -e tools
    }
    G checkout -q --detach
    T=$(tagged :)
    T2=$(tagged "echo 'const a = 2;' > src/a.zig")
    T3=$(tagged "echo '// extra' >> include/ztcl.h")
    export FAKE_UP=$tmp/up FAKE_SWAP= FAKE_SWAP_AFTER= FAKE_MOVE= FAKE_DOWN=
    # Append mode: on Windows tclsh and the programs that it starts each
    # write at their own offset of the file and overwrite each other.
    sign() { rm -rf "$FAKE_UP"; mkdir "$FAKE_UP"; : > "$tmp/sign.out"; draft=$1; shift; FAKE_DRAFT=$draft PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/sign.tcl" 1.0.0 "$@" >> "$tmp/sign.out" 2>&1; }
    : > "$FAKE_LOG"
    sign true --dry --key-cmd "echo $secret" && ok "release-sign --dry" || bad "release-sign --dry: $(tail -5 "$tmp/sign.out")"
    grep -q "the tag v1.0.0 is the commit $FAKE_COMMIT" "$tmp/sign.out" && ok "the commit of the tag is shown" || bad "the commit of the tag is not shown"
    grep -q "release upload\|release edit" "$FAKE_LOG" && bad "--dry uploads or publishes" || ok "--dry uploads nothing"
    grep -q "$secret" "$tmp/sign.out" && bad "the key is printed" || ok "the key is not printed"
    : > "$FAKE_LOG"
    sign true --key-cmd "echo $secret" && grep -q "release upload .*SHA256SUMS.sig" "$FAKE_LOG" && ! grep -q "release edit" "$FAKE_LOG" && ok "the signing tool uploads and does not publish" || bad "the signing tool: $(tail -5 "$tmp/sign.out")"
    grep -q "Now approve the run: https://github.com/beetlebugorg/ztcl/actions/runs/7$" "$tmp/sign.out" && ok "the address of the run is shown" || bad "the address of the run is not shown: $(tail -2 "$tmp/sign.out")"
    : > "$FAKE_LOG"
    sign true --dry --key-cmd "echo $other" && bad "a wrong key passes" || ok "a wrong key stops"
    sign false --dry --key-cmd "echo $secret" && bad "a published release passes" || ok "a release that is not a draft stops"
    : > "$FAKE_LOG"
    (FAKE_NOPROOF=SHA256SUMS ; export FAKE_NOPROOF; sign true --dry --key-cmd "echo $secret") && bad "a file with no attestation passes" || ok "a file with no attestation stops"
    grep -q "release upload\|release edit" "$FAKE_LOG" && bad "a file with no attestation uploads" || ok "a file with no attestation uploads nothing"
    (FAKE_NOPROOF=ztcl-runtime-1.0.0-x86_64-linux.gz ; export FAKE_NOPROOF; sign true --dry --key-cmd "echo false-key-cmd-ran") && bad "an archive with no attestation passes" || { grep -q "false-key-cmd-ran\|key is not" "$tmp/sign.out" && bad "the key is read before the attestations" || ok "an archive with no attestation stops before the key"; }
    (FAKE_COMMIT=$T FAKE_TAGGED=$T FAKE_ONMAIN=$P; export FAKE_COMMIT FAKE_TAGGED FAKE_ONMAIN; sign true --dry --key-cmd "echo $secret") && grep -q "plus 3 generated files of the bindings, byte for byte" "$tmp/sign.out" && ok "the tag of release-tag.tcl passes" || bad "the tag of release-tag.tcl: $(tail -3 "$tmp/sign.out")"
    (FAKE_COMMIT=$T2 FAKE_TAGGED=$T2 FAKE_ONMAIN=$P; export FAKE_COMMIT FAKE_TAGGED FAKE_ONMAIN; sign true --dry --key-cmd "echo $secret") && bad "a tag that changes src/ passes" || ok "a tag that changes src/ stops"
    (FAKE_COMMIT=$T3 FAKE_TAGGED=$T3 FAKE_ONMAIN=$P; export FAKE_COMMIT FAKE_TAGGED FAKE_ONMAIN; sign true --dry --key-cmd "echo $secret") && bad "a tag with a changed generated file passes" || ok "a tag with a changed generated file stops"
    (FAKE_COMMIT=$T FAKE_TAGGED=$T FAKE_ONMAIN=; export FAKE_COMMIT FAKE_TAGGED FAKE_ONMAIN; sign true --dry --key-cmd "echo $secret") && bad "a commit whose parent is off main passes" || ok "a commit whose parent is off main stops"
    (FAKE_ONMAIN=; export FAKE_ONMAIN; sign true --dry --key-cmd "echo $secret") && bad "a commit off main passes" || ok "a commit off main with no parent stops"
    (FAKE_TAGGED=1111111111111111111111111111111111111111 ; export FAKE_TAGGED; sign true --dry --key-cmd "echo $secret") && bad "an attestation of another commit passes" || ok "an attestation of another commit stops"
    : > "$FAKE_LOG"
    (FAKE_SWAP=SHA256SUMS; export FAKE_SWAP; sign true --dry --key-cmd "echo $secret") && bad "a draft that changes during a dry run passes" || ok "a draft that changes during a dry run stops"
    (FAKE_SWAP=ztcl-runtimes-1.0.0.json; export FAKE_SWAP; sign true --key-cmd "echo $secret") && bad "a draft that changes during the signing passes" || { grep -q "approve the run:" "$tmp/sign.out" && bad "a changed draft asks for the approval" || ok "a draft that changes during the signing asks for no approval"; }
    # The tag moves, and each file of the draft stays the same.
    : > "$FAKE_LOG"
    (FAKE_MOVE="attestation verify"; export FAKE_MOVE; sign true --dry --key-cmd "echo $secret") && bad "a tag that moves during a dry run passes" || { grep -q "the tag v1.0.0 is at 2222" "$tmp/sign.out" && ok "a tag that moves during a dry run stops" || bad "a tag that moves during a dry run: $(tail -3 "$tmp/sign.out")"; }
    (FAKE_MOVE="release upload"; export FAKE_MOVE; sign true --key-cmd "echo $secret") && bad "a tag that moves during the signing passes" || { grep -q "approve the run:" "$tmp/sign.out" && bad "a moved tag asks for the approval" || ok "a tag that moves during the signing asks for no approval"; }
    # The signatures of a run that stopped after its upload are in the draft.
    echo old > "$tmp/fake/SHA256SUMS.sig"; echo old > "$tmp/fake/ztcl-runtimes-1.0.0.json.sig"
    sign true --dry --key-cmd "echo $secret" && ok "a dry run after a run that stopped" || bad "a dry run after a run that stopped: $(tail -3 "$tmp/sign.out")"
    echo old > "$tmp/fake/other.sig"
    sign true --dry --key-cmd "echo $secret" && bad "another .sig file in the draft passes" || ok "another .sig file in the draft stops"
    rm "$tmp/fake"/*.sig
    # Each runtime of src/cli/runtimes.zig and each archive of release.yml has a
    # name that fits, so a new file is red here and not on the release day.
    { sed -n 's/^    \.{ \.name = "\([a-z0-9_-]*\)".*/ztcl-runtime-1.0.0-\1.gz/p' src/cli/runtimes.zig
      sed -n 's/^        target: \[\(.*\)\]$/\1/p' .github/workflows/release.yml | tr -d ' ' | tr ',' '\n' | sed 's/.*/ztcl-1.0.0-&.tar.gz/'; } > "$tmp/names"
    cat > "$tmp/names.tcl" <<'TCL'
source [lindex $argv 0]
set n 0
while {[gets stdin name] >= 0} {
    incr n
    if {![fitsVersion $name 1.0.0] || [fitsVersion $name 1.0.0-rc.1]} { puts "no rule for $name"; exit 1 }
}
if {$n < 20} { puts "only $n names found"; exit 1 }
TCL
    tclsh "$tmp/names.tcl" tools/release/draft.tcl < "$tmp/names" > "$tmp/out" && ok "each file of a release has a rule for its name" || bad "names: $(cat "$tmp/out")"
    # A file of a release candidate, in SHA256SUMS and with an attestation.
    fits() { (cd "$1" && rm -f SHA256SUMS && : > "$2" && sums | grep -v "\.sig$" > ../sums.txt && mv ../sums.txt SHA256SUMS); }
    fits "$tmp/fake" ztcl-1.0.0-rc.1-x86_64-windows.zip
    sign true --dry --key-cmd "echo false-key-cmd-ran" && bad "a file of another version passes" || { grep -q "names ztcl-1.0.0-rc.1-x86_64-windows.zip, which is no file of ztcl 1.0.0" "$tmp/sign.out" && ok "a file of another version stops before the key" || bad "a file of another version: $(tail -3 "$tmp/sign.out")"; }
    rm "$tmp/fake/ztcl-1.0.0-rc.1-x86_64-windows.zip"
    fits "$tmp/fake" ztcl-1.0.0-x86_64-windows.zip
    sign true --dry --key-cmd "echo $secret" && ok "a file of this version passes" || bad "a file of this version: $(tail -3 "$tmp/sign.out")"
    echo x >> "$tmp/fake/ztcl-runtime-1.0.0-x86_64-linux.gz"
    sign true --dry --key-cmd "echo $secret" && bad "a changed file passes" || ok "a changed file of the draft stops"

    # tools/release/publish.tcl, the job after the approval, on a draft
    # that the tool above signed.
    base=$tmp/base; mkdir "$base"
    cp "$tmp/dist/ztcl-runtime-1.0.0-x86_64-linux.gz" "$tmp/dist/ztcl-runtimes-1.0.0.json" "$base/"
    (cd "$base" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
    printf '%s\n' "$secret" | "$tmp/sign" "$base/SHA256SUMS" > /dev/null
    printf '%s\n' "$secret" | "$tmp/sign" "$base/ztcl-runtimes-1.0.0.json" > /dev/null
    export FAKE_REL=$tmp/pub FAKE_REVIEWERS=1
    fresh() { rm -rf "$FAKE_REL" "$FAKE_UP"; mkdir "$FAKE_UP"; cp -R "$base" "$FAKE_REL"; : > "$FAKE_LOG"; }
    publish() { : > "$tmp/pub.out"; FAKE_DRAFT=$1 PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/publish.tcl" "${2:-1.0.0}" "$FAKE_COMMIT" >> "$tmp/pub.out" 2>&1; }
    # stops NAME TEXT: the publish failed with TEXT, and made nothing public.
    stops() { if grep -q -- "--draft=false" "$FAKE_LOG"; then bad "publish: $1 is public"; elif grep -q -- "$2" "$tmp/pub.out"; then ok "publish: $1 stops"; else bad "publish: $1: $(tail -3 "$tmp/pub.out")"; fi; }
    fresh; publish true && grep -q "release edit v1.0.0 .*--draft=false --latest" "$FAKE_LOG" && ok "publish: a signed draft is public" || bad "publish: a signed draft: $(tail -5 "$tmp/pub.out")"
    fresh; FAKE_REVIEWERS=0 publish true && bad "publish: no reviewer passes" || stops "an environment with no reviewer" "no required reviewer"
    fresh; FAKE_REVIEWERS=error publish true && bad "publish: unknown reviewers pass" || stops "no answer about the reviewers" "gh api"
    fresh; publish false && bad "publish: a public release passes" || stops "a release that is not a draft" "is not a draft"
    fresh; rm "$FAKE_REL/SHA256SUMS.sig"; publish true && bad "publish: no signature passes" || stops "a draft with no signature" "has no SHA256SUMS.sig"
    fresh; rm "$FAKE_REL/ztcl-runtimes-1.0.0.json.sig"; publish true && bad "publish: an unsigned manifest passes" || stops "a manifest with no signature" "has no ztcl-runtimes-1.0.0.json.sig"
    fresh; printf '%s\n' "$other" | "$tmp/sign" "$FAKE_REL/SHA256SUMS" > /dev/null; publish true && bad "publish: another key passes" || stops "a signature of another key" "SHA256SUMS.sig is not a signature"
    fresh; printf '%s\n' "$other" | "$tmp/sign" "$FAKE_REL/ztcl-runtimes-1.0.0.json" > /dev/null; publish true && bad "publish: a manifest of another key passes" || stops "a manifest signed by another key" "json.sig is not a signature"
    fresh; echo x >> "$FAKE_REL/ztcl-runtime-1.0.0-x86_64-linux.gz"; publish true && bad "publish: a changed file passes" || stops "a changed file" "does not match SHA256SUMS"
    fresh; echo x > "$FAKE_REL/extra.zip"; publish true && bad "publish: an extra file passes" || stops "a file that SHA256SUMS does not name" "extra.zip is in"
    fresh; fits "$FAKE_REL" ztcl-1.0.0-rc.1-x86_64-windows.zip; printf '%s\n' "$secret" | "$tmp/sign" "$FAKE_REL/SHA256SUMS" > /dev/null; publish true && bad "publish: a file of another version passes" || stops "a file of another version" "is no file of ztcl 1.0.0"
    fresh; publish true 1.0.1 && bad "publish: the files of another version pass" || stops "a version with no such tag" "commit of v1.0.1"
    fresh; FAKE_TAGGED=1111111111111111111111111111111111111111 publish true && bad "publish: files of another commit pass" || stops "a signed file set of another commit" "no build attestation"
    fresh; FAKE_MOVE="environments/release" publish true && bad "publish: a moved tag passes" || stops "a tag that moved" "this run is of"
    fresh; FAKE_MOVE="attestation verify" publish true && bad "publish: a tag that moves passes" || stops "a tag that moves during the check" "it stays a draft"
    fresh; FAKE_SWAP=ztcl-runtimes-1.0.0.json publish true && bad "publish: a changing draft passes" || stops "a draft that changes during the check" "it stays a draft"
    again() { grep -q -- "--draft=true" "$FAKE_LOG" && ok "publish: $1 makes a draft again" || bad "publish: $1 stays public"; }
    fresh; FAKE_SWAP_AFTER=ztcl-runtimes-1.0.0.json publish true && bad "publish: a release that changes passes" || again "a release that changes after the publish"
    fresh; FAKE_MOVE="--draft=false" publish true && bad "publish: a tag that moves after it passes" || again "a tag that moves after the publish"
    fresh; FAKE_DOWN=1 publish true && bad "publish: a publish that nobody checked passes" || again "no answer after the publish"

    # The guest image: the draft vm-image-v4, after the public vm-image-v3.
    export FAKE_TAG=vm-image-v4 FAKE_WORKFLOW=vm-image-release.yml FAKE_ENV=vm-release FAKE_REL=$tmp/img
    # image NAME VERSION COUNTER: the files of a draft, with no signature.
    image() {
        rm -rf "$FAKE_REL" "$FAKE_UP"; mkdir "$FAKE_REL" "$FAKE_UP"; : > "$FAKE_LOG"
        printf '{"format":1,"name":"%s","version":"%s","counter":%s,"min_ztcl":"0.1.0"}\n' "$1" "$2" "$3" > "$FAKE_REL/manifest.json"
        echo kernel > "$FAKE_REL/arm64-Image"
        (cd "$FAKE_REL" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
    }
    isign() { mkdir -p "$FAKE_UP"; FAKE_DRAFT=true PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/sign.tcl" "$@" > "$tmp/sign.out" 2>&1; }
    # nosig NAME TEXT: the signing stopped with TEXT, and uploaded nothing.
    nosig() { if grep -q "release upload" "$FAKE_LOG"; then bad "image: $1 is signed"; elif grep -q -- "$2" "$tmp/sign.out"; then ok "image: $1 gets no signature"; else bad "image: $1: $(tail -3 "$tmp/sign.out")"; fi; }
    image ztcl-guest 4 7
    isign 4 --image --key-cmd "echo $secret" && grep -q "release upload vm-image-v4 .*SHA256SUMS.sig .*manifest.json.sig" "$FAKE_LOG" && grep -q "^vm-image-verify" "$FAKE_LOG" && ! grep -q "release edit" "$FAKE_LOG" && ok "image: the signing tool signs a draft" || bad "image: the signing tool: $(tail -5 "$tmp/sign.out")"
    grep -q "version 4, counter 7" "$tmp/sign.out" && ! grep -q "$secret" "$tmp/sign.out" && ok "image: the counter is shown, and the key is not" || bad "image: the output: $(cat "$tmp/sign.out")"
    image ztcl-guest 4 6; isign 4 --image --key-cmd "echo $secret" || true; nosig "a counter that is not higher" "is not higher than the counter 6 of vm-image-v3"
    image ztcl-guest 5 7; isign 4 --image --key-cmd "echo $secret" || true; nosig "a manifest of another version" "is of the version 5"
    image ztcl-guest-test 4 7; isign 4 --image --key-cmd "echo $secret" || true; nosig "a manifest of the test image" "is of the image ztcl-guest-test"
    image ztcl-guest 4 7; FAKE_IMAGE=no isign 4 --image --key-cmd "echo $secret" || true; nosig "an image that ztcl refuses" "failed: zig build"
    image ztcl-guest 4 7; FAKE_NOPROOF=arm64-Image isign 4 --image --key-cmd "echo $secret" || true; nosig "a file with no attestation" "no build attestation of vm-image-release.yml"
    image ztcl-guest 4 7; FAKE_ONMAIN= isign 4 --image --key-cmd "echo $secret" || true; nosig "a tag off main" "is not on main"
    image ztcl-guest 4 7; FAKE_COMMIT=$T FAKE_TAGGED=$T FAKE_ONMAIN=$P isign 4 --image --key-cmd "echo $secret" || true; nosig "a tag with generated files on top of main" "is not on main"
    image ztcl-guest 4 7; isign 4 --image --key-cmd "echo $other" || true; nosig "a wrong key" "is not a signature"
    ipublish() { : > "$tmp/pub.out"; FAKE_DRAFT=true PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/publish.tcl" --image 4 "$FAKE_COMMIT" >> "$tmp/pub.out" 2>&1; }
    signed() { image "$@"; for f in SHA256SUMS manifest.json; do printf '%s\n' "$secret" | "$tmp/sign" "$FAKE_REL/$f" > /dev/null; done; }
    signed ztcl-guest 4 7; ipublish && grep -q "release edit vm-image-v4 .*--draft=false --prerelease --latest=false" "$FAKE_LOG" && ok "publish: a signed image is a pre-release" || bad "publish: a signed image: $(tail -5 "$tmp/pub.out")"
    signed ztcl-guest 4 7; FAKE_REVIEWERS=0 ipublish && bad "publish: an image with no reviewer passes" || stops "an image with no reviewer" "vm-release. has no required reviewer"
    signed ztcl-guest 4 7; rm "$FAKE_REL/manifest.json.sig"; ipublish && bad "publish: an unsigned image passes" || stops "an image with no signature" "has no manifest.json.sig"
    signed ztcl-guest 4 7; rm "$FAKE_REL/SHA256SUMS.sig"; ipublish && bad "publish: an image with unsigned sums passes" || stops "an image with unsigned sums" "has no SHA256SUMS.sig"
    signed ztcl-guest 4 7; echo x >> "$FAKE_REL/arm64-Image"; ipublish && bad "publish: a changed image passes" || stops "a changed file of an image" "does not match SHA256SUMS"
    signed ztcl-guest 5 7; ipublish && bad "publish: an image of another version passes" || stops "an image of another version" "is of the version 5"
    signed ztcl-guest 4 7; FAKE_IMAGE=no ipublish && bad "publish: an image that ztcl refuses passes" || stops "an image that ztcl refuses" "failed: zig build"
fi

# The step "Draft release" of release.yml with a fake gh: it makes a draft,
# replaces the files of a draft, and never touches a public release.
mkdir -p "$tmp/step/bin" "$tmp/step/dist"
printf '## v1.0.0 (2026-01-01)\n\ntext\n' > "$tmp/step/CHANGELOG.md"
echo x > "$tmp/step/dist/x"
awk '/^      - name: Draft release$/ {f = 1} f && /^      - uses:/ {exit} r {sub(/^          /, ""); print} f && /^        run: \|$/ {r = 1}' .github/workflows/release.yml > "$tmp/step/run.sh"
cat > "$tmp/step/bin/gh" <<'FAKE'
#!/bin/sh
echo "$*" >> "$STEP_LOG"
if [ "$1 $2" = "release view" ]; then [ -n "$STEP_DRAFT" ] || exit 1; echo "$STEP_DRAFT"; fi
FAKE
chmod +x "$tmp/step/bin/gh"
step() { : > "$tmp/step/log"; (cd "$tmp/step" && STEP_DRAFT=$1 STEP_LOG=$tmp/step/log TAG=v1.0.0 PATH="$tmp/step/bin:$PATH" sh run.sh > out 2>&1); }
step "" && grep -q "release create v1.0.0 dist/x .*--draft$" "$tmp/step/log" && ok "the workflow makes a draft" || bad "the workflow makes no draft: $(cat "$tmp/step/log" "$tmp/step/out")"
step true && grep -q "release upload v1.0.0 dist/x --clobber" "$tmp/step/log" && ok "the workflow replaces the files of a draft" || bad "the workflow does not replace the files of a draft"
step false && bad "the workflow changes a public release" || { grep -q "upload\|edit\|create" "$tmp/step/log" && bad "the workflow writes to a public release" || ok "the workflow leaves a public release as it is"; }
grep -E -q -- '--draft=false|--latest|secrets\.' .github/workflows/release.yml && bad "release.yml publishes by itself or reads a secret" || ok "release.yml publishes only with publish.tcl and reads no secret"
[ "$(awk '/^  [a-z-]+:$/ {job = $1} /^    environment: release$/ {e = job} /tclsh tools\/release\/publish.tcl/ {p = p job} END {print e p}' .github/workflows/release.yml)" = "publish:publish:" ] && ok "the job that publishes waits for the environment release" || bad "the job that publishes does not wait for the environment release"
# The guest image goes the same way, and no workflow reads a signing key.
grep -E -q -- '--draft=false|--latest|secrets[.:]' .github/workflows/vm-image-release.yml && bad "vm-image-release.yml publishes by itself or reads a secret" || ok "vm-image-release.yml publishes only with publish.tcl and reads no secret"
[ "$(awk '/^  [a-z-]+:$/ {job = $1} /^    environment: vm-release$/ {e = job} /tclsh tools\/release\/publish.tcl --image/ {p = p job} END {print e p}' .github/workflows/vm-image-release.yml)" = "publish:publish:" ] && ok "the job that publishes an image waits for the environment vm-release" || bad "the job that publishes an image does not wait for the environment vm-release"
if grep -r -q "SIGNING_KEY\|SIGNING_PASSPHRASE" .github; then bad "a workflow names a signing key: $(grep -r -l "SIGNING_KEY\|SIGNING_PASSPHRASE" .github)"; else ok "no workflow names a signing key"; fi
exit $fail
