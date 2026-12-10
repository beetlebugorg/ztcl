# References for the post-quantum algorithms

`ztcl::crypto` signs and checks ML-DSA signatures, and the TLS client offers the hybrid key exchange X25519MLKEM768 ([ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171)). The primitives are from `std.crypto` of the Zig standard library: `sign.mldsa` and `kem.ml_kem`. ztcl has no code of any of these sources.

## ML-DSA

NIST, "Module-Lattice-Based Digital Signature Standard", FIPS 204, August 2024. https://doi.org/10.6028/NIST.FIPS.204

**License:** a work of the United States government, in the public domain in the United States.

**How ztcl uses it:** the parameter sets ML-DSA-44, ML-DSA-65, and ML-DSA-87, the key generation from a seed of 32 bytes (ML-DSA.KeyGen_internal), the deterministic variant of the signature with the empty context, and the encoded lengths of the keys and the signatures. The tests compare the keys and the signatures with OpenSSL 3.6.

## ML-KEM

NIST, "Module-Lattice-Based Key-Encapsulation Mechanism Standard", FIPS 203, August 2024. https://doi.org/10.6028/NIST.FIPS.203

**License:** a work of the United States government, in the public domain in the United States.

**How ztcl uses it:** ML-KEM-768 in the hybrid group of TLS, and the check of the encapsulation key of section 7.2 on the server.

## The hybrid key exchange of TLS 1.3

K. Kwiatkowski, P. Kampanakis, B. Westerbaan, D. Stebila, "Post-quantum hybrid ECDHE-MLKEM Key Agreement for TLSv1.3", draft-ietf-tls-ecdhe-mlkem. https://datatracker.ietf.org/doc/draft-ietf-tls-ecdhe-mlkem/

**License:** the IETF Trust license of Internet-Drafts. ztcl copies no text and no code from it.

**How ztcl uses it:** the code point 0x11EC of X25519MLKEM768, the key share of the client (the ML-KEM-768 encapsulation key, then the X25519 public key), the key share of the server (the ML-KEM-768 ciphertext, then the X25519 public key), and the shared secret (the ML-KEM shared secret, then the X25519 shared secret).
