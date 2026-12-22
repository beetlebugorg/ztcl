# Crypto commands and fast kernels

This folder has two parts that share a name and little else:

- **The commands of `ztcl::crypto`** ([cmd.zig](cmd.zig)): hashes, HMACs, signatures, and random bytes for scripts. The math comes from `std.crypto` of Zig.
- **Fast inner loops for special CPU instructions** (the other files, except [tests.zig](tests.zig)). TLS, base64, and the JSON parser use them. They have no Tcl.

## How it works

**A command.** `ztcl::crypto hash sha256 $data` runs `cmdHash` in `cmd.zig`. It gets the bytes of the value, pays compute units for their length, calls the hash of `std.crypto`, and returns the digest as bytes.

**A fast loop.** A release program has to run on old CPUs, so the compiler may not use new instructions everywhere. `build.zig` compiles each of these files as a module of its own with the extra instructions turned on. The caller reads the features of the CPU at run time and uses the module only when the CPU has them. For AES-GCM, that check is in [src/tls/aead.zig](../tls/aead.zig). On any other CPU, the code of `std.crypto` runs.

## Where to look

| To change | Open |
|---|---|
| A subcommand, an algorithm, or an error | [cmd.zig](cmd.zig) |
| AES-GCM on x86-64, or on arm64 | [x86_avx2.zig](x86_avx2.zig), or [arm_aes.zig](arm_aes.zig) |
| ChaCha20-Poly1305 on x86-64 | [x86_chacha.zig](x86_chacha.zig) |
| Base64 and hex of `binary encode` and `binary decode` | [b64_simd.zig](b64_simd.zig), and `src/more.zig` for the tail and the errors |
| The JSON scan with AVX2 | [src/json/index.zig](../json/index.zig). [x86_json.zig](x86_json.zig) only compiles it again |
| Which instructions a module gets | `addCrypto` and `sharedModule` in `build.zig` |

## What to watch out for

- Never call one of these modules without the CPU check. The program stops on an older CPU.
- The functions of the modules take pointers and slices only. A vector argument has a different calling convention on the two sides.
- `random` is the one command that reads entropy, and it exists only with the capability `random`. When the host has no entropy it gives an error. Do not add a pseudo-random fallback.
- The other commands depend only on their arguments. The same seed and message give the same signature.
- MD5 and SHA-1 are there for old formats that name them. They are not safe against an attacker.

## How to test it

`zig build test` runs [tests.zig](tests.zig), with known test vectors, and the tests of `b64_simd.zig`. The AES and ChaCha code is tested through its caller: run `zig build tls-test`, and the Wycheproof set as [src/tls/wycheproof.zig](../tls/wycheproof.zig) describes.

## Read more

- [The module page](../../docs/modules/crypto.md)
- [The speed of TLS](../../docs/dev/tls-speed.md)
- [The papers and standards](../../docs/references/stdlib.md)
