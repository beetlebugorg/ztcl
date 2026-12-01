# References for the check of a vendor release

`src/vm/pgp.zig` checks the signed manifest of a program that a guest of `ztcl::vm` runs and that ztcl does not ship, such as Claude Code. It uses these sources. ztcl has no code of any of them.

## OpenPGP

P. Wouters, D. Huigens, J. Winter, Y. Niibe, "OpenPGP", RFC 9580, July 2024. https://www.rfc-editor.org/rfc/rfc9580

**License:** the IETF Trust license of RFCs. ztcl copies no text and no code from it.

**How ztcl uses it:** the ASCII armor and its CRC-24, the old and new packet headers, the version 4 public-key packet of RSA and its fingerprint, the version 4 signature packet, its subpackets (creation time, issuer key ID, issuer fingerprint, and the critical bit), the multiprecision integers, and the data that a signature of a binary document covers.

## RSA

K. Moriarty, B. Kaliski, J. Jonsson, A. Rusch, "PKCS #1: RSA Cryptography Specifications Version 2.2", RFC 8017, November 2016. https://www.rfc-editor.org/rfc/rfc8017

**How ztcl uses it:** the check of EMSA-PKCS1-v1_5 with SHA-512, through `std.crypto.Certificate.rsa` of the Zig standard library.

## The releases of Claude Code

Anthropic, "Set up Claude Code", the section "Verify the manifest signature". https://code.claude.com/docs/en/setup

**How ztcl uses it:** the address of the public key (`https://downloads.claude.ai/keys/claude-code.asc`) and its fingerprint `31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE`, the form of `manifest.json` (a SHA-256 and a size for each platform), and its detached signature `manifest.json.sig`. `src/vm/keys/claude-code.pgp` is the public-key packet of that key, and `src/vm/testdata/` has the manifest of release 2.1.333 and its signature, as the vendor publishes them.
