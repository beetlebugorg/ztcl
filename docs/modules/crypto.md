# Module `ztcl::crypto`

`ztcl::crypto` gives the MD5, SHA-1, SHA-256, SHA-384, and SHA-512 hashes and HMACs of bytes, checks the signatures of bytes, and signs bytes with an Ed25519 or ML-DSA seed. Each primitive is from `std.crypto` of the Zig standard library.

<!-- run: native -->
```tcl
package require ztcl::crypto
set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
set sig [ztcl::crypto sign ed25519 $seed hello]
puts [ztcl::crypto verify ed25519 [ztcl::crypto pubkey ed25519 $seed] hello $sig]   ;# 1
```

The module needs no capability. It is in each native build, and not in the WebAssembly builds: a page has the Web Crypto API. Each command is a pure function of its arguments and reads no entropy, so a script with the module stays deterministic. The module has no command that makes a new key: that needs entropy.

## Algorithms

| Algorithm | Use | `verify` | `sign`, `pubkey` |
|---|---|---|---|
| `ed25519` | The default choice (RFC 8032). | Yes | Yes |
| `ml-dsa-44`, `ml-dsa-65`, `ml-dsa-87` | The post-quantum choice (FIPS 204). Use `ml-dsa-65` if no format names a set. | Yes | Yes |
| `ecdsa-p256-sha256` | For compatibility only, with sites and devices that still use P-256. | Yes | No |

Use Ed25519 for a new signature. Use ML-DSA for a signature that must resist a quantum computer. An ML-DSA key and signature are larger: for ML-DSA-65, a key of 1,952 bytes and a signature of 3,309 bytes. ML-DSA signs with the deterministic variant of FIPS 204 and the empty context, so a seed and a message give the same signature each time.

`ecdsa-p256-sha256` stays in `verify` for compatibility. No public break of ECDSA on P-256 is known, but Chrome stops trusting P-256 CA keys in 2027, and there are reports of attacks. [ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171) has the plan and the sources.

<!-- run: native -->
```tcl
package require ztcl::crypto
set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
set sig [ztcl::crypto sign ml-dsa-65 $seed hello]
puts [string length $sig]   ;# 3309
puts [ztcl::crypto verify ml-dsa-65 [ztcl::crypto pubkey ml-dsa-65 $seed] hello $sig]   ;# 1
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::crypto)

| Command | Description |
|---|---|
| [`ztcl::crypto verify ?-encoding der\|raw? ALGORITHM PUBLICKEY MESSAGE SIGNATURE`](https://beetlebug.org/ztcl/reference/ztcl-crypto/verify/) | Checks the signature of a message. |
| [`ztcl::crypto sign ALGORITHM SEED MESSAGE`](https://beetlebug.org/ztcl/reference/ztcl-crypto/sign/) | Signs a message with an Ed25519 or ML-DSA seed. |
| [`ztcl::crypto pubkey ALGORITHM SEED`](https://beetlebug.org/ztcl/reference/ztcl-crypto/pubkey/) | Gives the public key of an Ed25519 or ML-DSA seed. |
| [`ztcl::crypto hash ALGORITHM DATA`](https://beetlebug.org/ztcl/reference/ztcl-crypto/hash/) | Gives the MD5, SHA-1, SHA-256, SHA-384, or SHA-512 digest of bytes. |
| [`ztcl::crypto hmac ALGORITHM KEY DATA`](https://beetlebug.org/ztcl/reference/ztcl-crypto/hmac/) | Gives the HMAC of bytes with a key. |

[//]: # (end commands)

## Cost

Each command charges one compute unit for each 4,096 bytes of the message, the data, and the key. The signature commands charge 64 more units for the work on the curve, and 256 more units for ML-DSA.

## Errors

| `errorCode` | When |
|---|---|
| `ZTCL CRYPTO ALG` | An unknown algorithm, or an algorithm that the subcommand does not have. |
| `ZTCL CRYPTO KEY` | A public key or a seed of the wrong length or form. |
| `ZTCL CRYPTO ENCODING` | `-encoding` with `ed25519` or ML-DSA. |

## Tests

`src/crypto/tests.zig` has the vectors of FIPS 180-4 ("abc", the empty string, and the two-block message), the 256 byte values, the vectors of RFC 4231 (tests 1, 2, and 6), the vectors of RFC 8032 (Ed25519, tests 1 and 2) and of RFC 6979 (P-256 with SHA-256, the message "sample"), the keys and the deterministic signatures of ML-DSA-44, ML-DSA-65, and ML-DSA-87 from OpenSSL 3.6, changed messages, changed signatures, and the errors.
