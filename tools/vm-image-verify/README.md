# vm-image-verify

`vm-image-verify DIR` checks a guest image release in DIR with the verifier of ztcl (`src/vmimage.zig`): the signature of `manifest.json` in `manifest.json.sig`, then the SHA-256 of each file of the manifest that DIR has. It prints the key, then each file, and exits with 1 on the first failure. [docs/dev/vm-image.md](../../docs/dev/vm-image.md) describes the release.

```sh
zig build vm-image-verify -- DIR
```

Not run here: it needs a guest image release (`tools/vm-guest/fetch-test-image.tcl`).
