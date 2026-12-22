# Signed manifests for tests

Small signed files for the tests of `ztcl::vm` images. Before a VM starts from a guest image, ztcl checks the signature of its manifest (`src/vmimage.zig`). These files are one good signature and several that ztcl must refuse.

| File | What it checks |
|---|---|
| `manifest.json` and `.sig.good` | A test image, signed with the test key: accepted in a test build |
| `.sig.namespace` | A signature for another purpose: refused |
| `.sig.untrusted` | A signature of an unknown key: refused |
| `.sig.embedder` | A key that an embedder adds |
| `release-name.json` and its signatures | A manifest with the name of a real release: the test key must not sign it |

## What to watch out for

- A signature covers the exact bytes. One changed space or line end in a `.json` file breaks each signature of it. Do not format these files.
- The test key is in the repository (`tools/vm-guest/testkey`), so anyone can sign with it. For that reason ztcl accepts it only in a test build or a Debug build with `-Dvm-test-key`, and only for an image name that ends in `-test`.

`zig build test` runs the tests that read these files, in `src/vmimage.zig`, `src/vmstore.zig`, and `src/vm_tests.zig`. [Guest images](../../docs/dev/vm-image.md) describes the format, the keys, and how to sign.
