# The command reference: ztcl::crypto. The format is in
# docs/dev/reference-format.md.

command ztcl::crypto {
    area ztcl
    since 1.0.0-beta.10
    setup {package require ztcl::crypto}
    synopsis {ztcl::crypto SUBCOMMAND ?ARG ...?}
    summary {Gives MD5, SHA-1, SHA-256, SHA-384, and SHA-512 hashes and HMACs of bytes, checks Ed25519, ML-DSA, and ECDSA P-256 signatures, and signs bytes with an Ed25519 or ML-DSA seed.}
    description {
        The hash and signature commands of `std.crypto` for a script: `hash` gives a digest, `hmac` gives an HMAC, `verify` checks an Ed25519 signature, an ML-DSA signature, or an ECDSA signature on P-256 with SHA-256, `sign` makes an Ed25519 or ML-DSA signature with a given seed, and `pubkey` gives the public key of a seed.

        Use Ed25519 by default. Use ML-DSA (FIPS 204) for a signature that must resist a quantum computer. `ecdsa-p256-sha256` is for compatibility only: `verify` checks it for sites and devices that still use P-256, and `sign` does not make it ([ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171)).

        Load the module with `package require ztcl::crypto`. It needs no capability: each command is a pure function of its arguments and reads no entropy. Each argument and each result is a byte string, as `binary` gives it. Each subcommand is also the command `ztcl::crypto::NAME`.
    }
    returns {The result of the subcommand.}
    cost {One compute unit for each 4,096 bytes of the message, the data, and the key, 64 more units for a signature command with Ed25519 or P-256, and 256 more units with ML-DSA.}
    page modules/crypto/
    names {ztcl::crypto::verify ztcl::crypto::sign ztcl::crypto::pubkey ztcl::crypto::hash ztcl::crypto::hmac ztcl::crypto::random}
    see {binary}
    example {
        set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
        set sig [ztcl::crypto sign ed25519 $seed hello]
        ztcl::crypto verify ed25519 [ztcl::crypto pubkey ed25519 $seed] hello $sig
    } 1
    error {ztcl::crypto bogus} {unknown or ambiguous subcommand "bogus": must be hash, hmac, pubkey, sign, or verify} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand verify {
        synopsis {ztcl::crypto verify ?-encoding der|raw? ALGORITHM PUBLICKEY MESSAGE SIGNATURE}
        summary {Checks the signature of a message.}
        description {Gives 1 when SIGNATURE is a valid signature of MESSAGE by the key PUBLICKEY, and 0 otherwise. ALGORITHM is `ed25519` (RFC 8032), `ml-dsa-44`, `ml-dsa-65`, or `ml-dsa-87` (FIPS 204, with the empty context), or `ecdsa-p256-sha256` (ECDSA on the curve P-256 with SHA-256 of the message). An Ed25519 key is 32 bytes. An ML-DSA key is the encoded public key of FIPS 204: 1,312, 1,952, or 2,592 bytes. A P-256 key is a SEC 1 point: 65 bytes uncompressed, or 33 bytes compressed. A signature of the wrong length or form gives 0. A key of the wrong form is an error.}
        returns {1 or 0.}
        see {{ztcl::crypto sign}}
        argument ALGORITHM {
            type string
            summary {`ed25519`, `ml-dsa-44`, `ml-dsa-65`, `ml-dsa-87`, or `ecdsa-p256-sha256`.}
            choice ed25519 {Ed25519 (RFC 8032). The default choice.}
            choice ml-dsa-44 {ML-DSA-44 (FIPS 204), the post-quantum choice: a key of 1,312 bytes and a signature of 2,420 bytes.}
            choice ml-dsa-65 {ML-DSA-65 (FIPS 204), the post-quantum choice: a key of 1,952 bytes and a signature of 3,309 bytes.}
            choice ml-dsa-87 {ML-DSA-87 (FIPS 204), the post-quantum choice: a key of 2,592 bytes and a signature of 4,627 bytes.}
            choice ecdsa-p256-sha256 {ECDSA on P-256 with SHA-256. For compatibility only ([ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171)).}
        }
        argument PUBLICKEY {
            type bytes
            summary {The public key, as raw bytes.}
        }
        argument MESSAGE {
            type bytes
            summary {The signed bytes.}
        }
        argument SIGNATURE {
            type bytes
            summary {The signature: 64 bytes for Ed25519; the bytes of FIPS 204 for ML-DSA; DER or raw for ECDSA.}
        }
        example {
            set pub [binary decode hex d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a]
            set sig [binary decode hex e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b]
            list [ztcl::crypto verify ed25519 $pub {} $sig] [ztcl::crypto verify ed25519 $pub x $sig]
        } {1 0}
        example {
            set pub [binary decode hex 0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299]
            set rs [binary decode hex efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8]
            ztcl::crypto verify -encoding raw ecdsa-p256-sha256 $pub sample $rs
        } 1
        example {
            set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
            set pub [ztcl::crypto pubkey ml-dsa-65 $seed]
            set sig [ztcl::crypto sign ml-dsa-65 $seed hello]
            list [ztcl::crypto verify ml-dsa-65 $pub hello $sig] [ztcl::crypto verify ml-dsa-65 $pub hullo $sig]
        } {1 0}
        error {ztcl::crypto verify rsa a b c} {bad algorithm "rsa": must be ed25519, ml-dsa-44, ml-dsa-65, ml-dsa-87, or ecdsa-p256-sha256} {ZTCL CRYPTO ALG}
        error {ztcl::crypto verify ml-dsa-65 abc {} {}} {an ML-DSA-65 public key is 1952 bytes} {ZTCL CRYPTO KEY}
        error {ztcl::crypto verify ed25519 abc {} {}} {an Ed25519 public key is 32 bytes} {ZTCL CRYPTO KEY}
        error {ztcl::crypto verify ed25519 a b} {wrong # args: should be "ztcl::crypto verify ?-encoding der|raw? algorithm publickey message signature"} {TCL WRONGARGS}
        option -encoding {
            value FORM
            type string
            default der
            summary {The form of an ECDSA signature: `der` (the default, as X.509 and WebAuthn give it) or `raw` (the 32 bytes of r, then the 32 bytes of s).}
            description {
                The option applies to `ecdsa-p256-sha256`. An Ed25519 signature is always the 64 raw bytes, and an ML-DSA signature is always the bytes of FIPS 204. A signature in the other form gives 0.
            }
            example {
                set pub [binary decode hex 0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299]
                set rs [binary decode hex efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8]
                list [ztcl::crypto verify -encoding raw ecdsa-p256-sha256 $pub sample $rs] [ztcl::crypto verify ecdsa-p256-sha256 $pub sample $rs]
            } {1 0}
            error {ztcl::crypto verify -encoding pem ecdsa-p256-sha256 a b c} {bad encoding "pem": must be der or raw} {TCL LOOKUP INDEX value}
        }
    }

    subcommand sign {
        synopsis {ztcl::crypto sign ALGORITHM SEED MESSAGE}
        summary {Signs a message with an Ed25519 or ML-DSA seed.}
        description {Gives the signature of MESSAGE by the key of the 32-byte SEED. An Ed25519 signature is 64 bytes. An ML-DSA signature is 2,420, 3,309, or 4,627 bytes. The signature uses no noise: ML-DSA uses the deterministic variant of FIPS 204, with the empty context. So a seed and a message give the same signature each time. The command makes no key: the caller gives the seed. The command does not sign with `ecdsa-p256-sha256`, which is for compatibility only ([ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171)).}
        returns {The signature, as bytes.}
        see {{ztcl::crypto verify} {ztcl::crypto pubkey}}
        argument ALGORITHM {
            type string
            summary {`ed25519` (the default choice), or `ml-dsa-44`, `ml-dsa-65`, or `ml-dsa-87` (the post-quantum choice).}
        }
        argument SEED {
            type bytes
            summary {The secret seed, 32 bytes.}
        }
        argument MESSAGE {
            type bytes
            summary {The bytes to sign.}
        }
        example {
            set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
            string range [binary encode hex [ztcl::crypto sign ed25519 $seed {}]] 0 15
        } e5564300c360ac72
        error {ztcl::crypto sign ed25519 abc x} {an Ed25519 seed is 32 bytes} {ZTCL CRYPTO KEY}
        example {
            set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
            string length [ztcl::crypto sign ml-dsa-65 $seed {}]
        } 3309
        error {ztcl::crypto sign rsa a b} {bad algorithm "rsa": must be ed25519, ml-dsa-44, ml-dsa-65, or ml-dsa-87} {ZTCL CRYPTO ALG}
        error {ztcl::crypto sign ml-dsa-65 abc x} {an ML-DSA-65 seed is 32 bytes} {ZTCL CRYPTO KEY}
    }

    subcommand pubkey {
        synopsis {ztcl::crypto pubkey ALGORITHM SEED}
        summary {Gives the public key of an Ed25519 or ML-DSA seed.}
        description {Gives the public key of the 32-byte SEED: 32 bytes for Ed25519, and the encoded public key of FIPS 204 for ML-DSA (1,312, 1,952, or 2,592 bytes). The ML-DSA key is the key of ML-DSA.KeyGen_internal with SEED as the value xi.}
        returns {The public key, as bytes.}
        see {{ztcl::crypto sign}}
        argument ALGORITHM {
            type string
            summary {`ed25519`, `ml-dsa-44`, `ml-dsa-65`, or `ml-dsa-87`.}
        }
        argument SEED {
            type bytes
            summary {The secret seed, 32 bytes.}
        }
        example {
            set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
            binary encode hex [ztcl::crypto pubkey ed25519 $seed]
        } d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a
        example {
            set seed [binary decode hex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
            string length [ztcl::crypto pubkey ml-dsa-44 $seed]
        } 1312
        error {ztcl::crypto pubkey ed25519 abc} {an Ed25519 seed is 32 bytes} {ZTCL CRYPTO KEY}
    }

    subcommand hash {
        synopsis {ztcl::crypto hash ALGORITHM DATA}
        summary {Gives the MD5, SHA-1, SHA-256, SHA-384, or SHA-512 digest of bytes.}
        description {Gives the MD5 (RFC 1321), SHA-1, SHA-256, SHA-384, or SHA-512 (FIPS 180-4) digest of the bytes of DATA: 16, 20, 32, 48, or 64 bytes. Each character of DATA below 256 is one byte, as `binary` gives it.}
        returns {The digest, as bytes.}
        see {{ztcl::crypto hmac} binary}
        argument ALGORITHM {
            type string
            summary {The name of the algorithm: `md5`, `sha1`, `sha256`, `sha384`, or `sha512`.}
            description {MD5 and SHA-1 are for formats that name them, such as the handshake of a WebSocket. They are not safe against an attacker.}
        }
        argument DATA {
            type bytes
            summary {The bytes to hash.}
        }
        example {binary encode hex [ztcl::crypto hash sha256 abc]} ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
        example {string length [ztcl::crypto hash sha512 {}]} 64
        example {binary encode hex [ztcl::crypto hash sha1 abc]} a9993e364706816aba3e25717850c26c9cd0d89d
        error {ztcl::crypto hash sha3 x} {bad algorithm "sha3": must be md5, sha1, sha256, sha384, or sha512} {ZTCL CRYPTO ALG}
        error {ztcl::crypto hash sha256} {wrong # args: should be "ztcl::crypto hash algorithm data"} {TCL WRONGARGS}
    }

    subcommand hmac {
        synopsis {ztcl::crypto hmac ALGORITHM KEY DATA}
        summary {Gives the HMAC of bytes with a key.}
        description {Gives the HMAC (RFC 2104) of the bytes of DATA with the bytes of KEY, on MD5, SHA-1, SHA-256, SHA-384, or SHA-512. The result has the length of the digest.}
        returns {The HMAC, as bytes.}
        see {{ztcl::crypto hash}}
        argument ALGORITHM {
            type string
            summary {The name of the algorithm: `md5`, `sha1`, `sha256`, `sha384`, or `sha512`.}
            description {MD5 and SHA-1 are for formats that name them, such as the handshake of a WebSocket. They are not safe against an attacker.}
        }
        argument KEY {
            type bytes
            summary {The key.}
        }
        argument DATA {
            type bytes
            summary {The bytes to authenticate.}
        }
        example {binary encode hex [ztcl::crypto hmac sha256 Jefe {what do ya want for nothing?}]} 5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843
        error {ztcl::crypto hmac sha3 k d} {bad algorithm "sha3": must be md5, sha1, sha256, sha384, or sha512} {ZTCL CRYPTO ALG}
        error {ztcl::crypto hmac sha256 k} {wrong # args: should be "ztcl::crypto hmac algorithm key data"} {TCL WRONGARGS}
    }

    subcommand random {
        synopsis {ztcl::crypto random COUNT}
        since 1.0.0-beta.23
        summary {Gives bytes of entropy from the embedder.}
        description {Gives COUNT bytes of entropy, for a new seed, a nonce, or the code of a pairing. The bytes come from the embedder: the `ztcl` program and the C API give the entropy of the system. With no source of entropy it is an error, and no pseudo-random generator takes its place. A recorded tape keeps the bytes, so a replay gives the same bytes. The command exists only with the `random` capability, and the ensemble lists it only then.}
        returns {COUNT bytes.}
        capability random
        flags {--allow random}
        cost {One compute unit for each 4,096 bytes.}
        see {{ztcl::crypto sign} {ztcl::crypto pubkey}}
        argument COUNT {
            type integer
            summary {The count of bytes, from 0 to 65,536.}
        }
        example {string length [ztcl::crypto random 32]} 32
        error {ztcl::crypto random 65537} {bad count "65537": must be from 0 to 65536} {ZTCL CRYPTO RANDOM}
        error {ztcl::crypto random} {wrong # args: should be "ztcl::crypto random count"} {TCL WRONGARGS}
    }
}
