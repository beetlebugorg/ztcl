# References for the standard library

The plan in [the design](../dev/stdlib.md) uses these sources. ztcl copies no code from them, except the SQLite amalgamation after decision 9 of the design. Each task checks the license of each source that it uses and adds the facts that it checked here.

## Zig standard library

Zig 0.16.0, `lib/std`: `std.json`, `std.http`, `std.crypto` (the TLS client, `Certificate`, the hashes, the AEADs, the signatures, `ff`, and `timing_safe`), `std.compress` (`flate` and `zstd`), `std.Io` (`Threaded`, `Uring`, `Kqueue`, `Dispatch`, and `fiber`), `std.tz`, and `std.Uri`. https://ziglang.org

**License:** MIT.

**How ztcl uses it:** ztcl calls these parts as its one dependency. The sizes and the gaps in the design come from the source of 0.16.0 and from small programs that reference each part.

The test runner of the unit tests (`tools/build/test_runner.zig`) follows the default test runner of Zig 0.17 (`lib/compiler/test_runner.zig`): the messages of `std.zig.Server`, a new testing allocator for each test, and the count of leaks. It adds the split of the tests into shards. [licenses/zig-MIT.txt](../../licenses/zig-MIT.txt) has the notice.

## The aio loop

- The io_uring manual pages of liburing (`io_uring_setup(2)`, `io_uring_enter(2)`), the epoll pages of the Linux man-pages project, and the `kqueue(2)` page of macOS. Read as documentation only.
- Microsoft Learn: "I/O Completion Ports", `GetQueuedCompletionStatusEx`, `AcceptEx`, `ConnectEx`, `WSARecv`, `WSASend`, `WSAGetOverlappedResult`, `CancelIoEx`, and the GUIDs `WSAID_ACCEPTEX` and `WSAID_CONNECTEX` of `mswsock.h`. `src/aio/iocp.zig` and `src/aio/win.zig` follow these pages.

## Tcl and its packages

- The core `http` package 2.9 and the `zlib` command of Tcl 8.6.16, and the core test files `http.test`, `zlib.test`, `clock.test`, `event.test`, `socket.test`, `timer.test`, `ioCmd.test`, `chanio.test`, and `coroutine.test`. https://github.com/tcltk/tcl, tag `core-8-6-16`. **License:** Tcl/Tk License (BSD style).
- tcllib: the manual pages and test files of `json`, `json::write`, `base64`, `base32`, `uuencode`, `uri`, `csv`, `sha1`, `sha256`, `md5`, `crc32`, `uuid`, `logger`, `cmdline`, `fileutil`, `websocket`, and the other packages of the API table in the design. https://core.tcl-lang.org/tcllib. **License:** BSD style; each task checks it.
- TclTLS: the manual page of `tls::socket`, `tls::import`, `tls::handshake`, and `tls::status`. https://core.tcl-lang.org/tcltls. **License:** each task checks it.

**How ztcl uses them:** the names, options, results, and error messages of the commands that the design wraps. The test files run as outside files.

## JSON

The JSON parser of ztcl implements the simdjson algorithm in Zig. The code in `src/json/` is new: ztcl copies no code, no lookup table, and no constant set from simdjson. [licenses/simdjson-NOTICE.txt](../../licenses/simdjson-NOTICE.txt) has the notice.

- simdjson, https://github.com/simdjson/simdjson. **License:** Apache-2.0 or MIT. **What ztcl takes:** the two stages of the parser. Stage 1 (`src/json/index.zig`) makes bit masks of 64 bytes for the quotes, the backslashes, the white space, and the operators, finds the escaped bytes with an add of the starts of the backslash runs, makes the string mask with a prefix XOR of the quotes, and writes the positions of the structural bytes. Stage 2 (`src/json/build.zig`) walks the positions with a stack and makes the values. simdjson is also a peer in the benchmarks (`bench/stdlib/json/bench_c.cpp` runs it as an outside program).
- Geoff Langdale and Daniel Lemire, "Parsing Gigabytes of JSON per Second", The VLDB Journal 28 (2019), https://arxiv.org/abs/1902.08318. **What ztcl takes:** the method of stage 1 above, the carry of the escape state, of the string state, and of the scalar state from one block to the next, and the write of eight positions at a time with a count of the bits.
- John Keiser and Daniel Lemire, "Validating UTF-8 In Less Than One Instruction Per Byte", Software: Practice and Experience 51 (2021), https://arxiv.org/abs/2010.03090. **What ztcl takes:** the idea to check only the blocks that have a byte above 127. The check of such a block is a byte state machine of RFC 3629, so ztcl does not use the lookup method of the paper.
- Daniel Lemire, "Number Parsing at a Gigabyte per Second", Software: Practice and Experience 51 (2021), https://arxiv.org/abs/2101.11408. **What ztcl takes:** a double with at most 19 digits and an exponent of 22 or less is exact with one multiply or one divide by a power of ten (the fast path of Clinger, as the paper gives it). A double with at most 19 digits and no fast path uses the Eisel-Lemire step of sections 5 and 6 on the parsed mantissa (`src/json/number.zig`). Its 128-bit table of the powers of five is made at compile time with the rules of the paper: a power with a positive exponent is truncated, and a power with a negative exponent is rounded up. The code of the step follows `std.fmt.parse_float/convert_eisel_lemire.zig` of Zig 0.16.0 (MIT, [licenses/zig-std-MIT.txt](../../licenses/zig-std-MIT.txt)). Other doubles go to `std.fmt.parseFloat`, which has an exact fallback.
- RFC 8259, The JavaScript Object Notation (JSON) Data Interchange Format. The grammar.
- JSONTestSuite, Nicolas Seriot, https://github.com/nst/JSONTestSuite. **License:** MIT. The conformance gate: `zig build json-test` runs its `test_parsing/` files as outside files. The repository has no copy.
- nativejson-benchmark, Milo Yip, https://github.com/miloyip/nativejson-benchmark: `twitter.json`, `canada.json`, and `citm_catalog.json`, fetched by `bench/stdlib/fetch.sh` with a SHA-256 of each file. The repository has no copy.
- yyjson, https://github.com/ibireme/yyjson. **License:** MIT. A peer in the benchmarks only.

## HTTP

- RFC 9110 (semantics), RFC 9112 (HTTP/1.1), RFC 9113 (HTTP/2), RFC 7541 (HPACK), RFC 9218 (priorities), RFC 6455 (WebSockets), RFC 8441 (WebSockets over HTTP/2), RFC 7301 (ALPN), and the HTML standard section on server-sent events.
- RFC 9112 and RFC 9110 for `src/stdlib/http1/server.zig`, the parser of HTTP/1.1 requests and the writer of responses. The code is new, from the text of the two RFCs. The sections and the choices where an RFC gives one:

  | Rule | Section | What ztcl does |
  |---|---|---|
  | The end of a line, a bare CR | RFC 9112, 2.2 | Refuses a bare LF, which the RFC permits a server to accept, and a bare CR. |
  | An empty line before the request line | RFC 9112, 2.2 | Drops one. |
  | White space after the request line | RFC 9112, 2.2 | Refuses the request. |
  | The version | RFC 9112, 2.3 | Reads 1.0 and 1.1. Another version gives 505. |
  | The request line | RFC 9112, 3 | One space between the parts. The limit is above the 8,000 bytes that the RFC recommends. A longer line gives 414. |
  | The method | RFC 9112, 3.1; RFC 9110, 5.6.2 | A token. |
  | The target | RFC 9112, 3.2.1 to 3.2.4 | The origin form only. Refuses the other three forms, and the method CONNECT. |
  | Host | RFC 9112, 3.2; RFC 9110, 7.2 | One in HTTP/1.1, and at most one in HTTP/1.0. |
  | A space before the colon | RFC 9112, 5.1 | Refuses the request with 400. |
  | An obsolete line fold | RFC 9112, 5.2 | Refuses the request with 400. |
  | The bytes of a value | RFC 9110, 5.5 | Refuses each control but the tab, in a request and in a response. |
  | The size of the fields | RFC 9110, 5.4; RFC 6585, 5 | Gives 431 above the limit. |
  | Transfer-Encoding | RFC 9112, 6.1 and 6.3 | One `chunked` in HTTP/1.1. Another coding gives 400. |
  | Transfer-Encoding with Content-Length | RFC 9112, 6.1 and 6.3 | Refuses the request with 400. |
  | Content-Length | RFC 9112, 6.2 and 6.3; RFC 9110, 8.6 | Reads equal values as one. Two different values and a value that is not a number give 400. |
  | A body above the limit | RFC 9110, 15.5.14 | Gives 413 before it reads the body. |
  | A chunk size | RFC 9112, 7.1 | A size past 64 bits gives 413. |
  | Chunk extensions | RFC 9112, 7.1.1 | Drops them. One limit counts them with the rest of the framing. |
  | Trailers | RFC 9112, 7.1.2; RFC 9110, 6.5 | Checks and drops them. |
  | `Expect: 100-continue` | RFC 9110, 10.1.1 | Sets a flag in HTTP/1.1 when a body follows. |
  | The date | RFC 9110, 5.6.7 and 6.6.1 | Writes IMF-fixdate when the host gives a time. |
  | A response with no body | RFC 9112, 6.3; RFC 9110, 8.6 | A status 1xx, 204, or 304 gets no body and no Content-Length. |
  | The status 205 | RFC 9110, 15.3.6 | Writes a Content-Length of 0 and no body. |
  | Response splitting | RFC 9112, 11.1 | The writer refuses a field name that is not a token and a value with a control. |
- h2spec, https://github.com/summerwind/h2spec. **License:** MIT. The HTTP/2 conformance gate, run as an outside program.
- `hpack-test-case`, HTTP/2 Japan Community, https://github.com/http2jp/hpack-test-case. **License:** MIT. Test data: `zig build hpack-corpus -- DIR` reads its stories. The repository has no copy.
- nghttp2, https://nghttp2.org. **License:** MIT. `h2load` and the reference server `nghttpd` in the benchmarks only.
- `src/h2/hpack_tables.zig` has the static table (appendix A), the Huffman code (appendix B), and the examples of appendix C.3 to C.6 of RFC 7541, from the text of the RFC by `tools/gen/hpack-tables.tcl`.
- The Autobahn test suite, https://github.com/crossbario/autobahn-testsuite. The WebSocket gate.
- TechEmpower Framework Benchmarks, the plaintext and JSON test rules, https://www.techempower.com/benchmarks/.
- The WHATWG URL standard and its `urltestdata.json`, https://url.spec.whatwg.org.
- AWS Signature Version 4: "Signature Version 4 signing process" and the test suite of the AWS General Reference, https://docs.aws.amazon.com/general/latest/gr/signature-version-4.html and https://docs.aws.amazon.com/general/latest/gr/signature-v4-test-suite.html. **What ztcl takes:** vectors 1, 2, 6, and 7 of `src/cloud/sigv4.zig`.

## TLS

- RFC 8446 (TLS 1.3), RFC 8448 (example handshake traces), RFC 5869 (HKDF), RFC 5280 (X.509), RFC 6125 (host names), RFC 6066 (SNI), RFC 7748 (X25519), RFC 8032 (Ed25519), RFC 8017 (RSA), RFC 8439 (ChaCha20-Poly1305).
- `src/tls/testdata/rfc8448.txt` has the values of the five traces of RFC 8448. `tools/gen/rfc8448-vectors.tcl` makes it from the text of the RFC.
- Project Wycheproof, https://github.com/C2SP/wycheproof. Test sets for the primitives.
- x509-limbo, https://github.com/C2SP/x509-limbo. The chain validation cases.
- tlsfuzzer, https://github.com/tlsfuzzer/tlsfuzzer. It runs as an outside program. ztcl reads no source of it. Task 21 records its license.
- OpenSSL 3 (`s_client`, `s_server`, `s_time`, `speed`) and curl. Interop peers.
- Reparaz, Balasch, and Verbauwhede, "Dude, is my code constant time?", DATE 2017. The timing test method.
- Shay Gueron and Michael E. Kounavis, "Intel Carry-Less Multiplication Instruction and its Usage for Computing the GCM Mode", Intel white paper 323640 (2010). **What ztcl takes:** in `src/crypto/x86_avx2.zig`, the GHASH of the byte-reversed blocks with the key shifted left by one bit, the reduction with two carry-less multiplications, the aggregated reduction of 8 blocks with the powers H^1 to H^8, and the AES-128 and AES-256 key expansion with AESKEYGENASSIST. The code is new.
- Zig 0.17.0, `lib/std/crypto/ghash_polyval.zig` (MIT, [licenses/zig-std-MIT.txt](../../licenses/zig-std-MIT.txt)). **What ztcl takes:** the same GHASH method as above, in `std.crypto`; `src/crypto/x86_avx2.zig` uses its order of the operations of the reduction and its constant 0xC2 << 56.
- RFC 8439 sections 2.1 to 2.8 for `src/crypto/x86_chacha.zig`. The Poly1305 with two 64-bit limbs and the fold of the bits from 2^130 up with a multiply by 5 is the method of the scalar Poly1305 of `std.crypto` of Zig 0.17.0 (MIT); the code is new.
- Martin Goll and Shay Gueron, "Vectorization of Poly1305 Message Authentication Code", ITNG 2015. **What ztcl takes:** in `src/crypto/x86_chacha.zig`, the 4 lanes of five 26-bit limbs, the step h = h * r^4 + m, and the end with the powers r^4 to r^1. The code is new.
- Intel 64 and IA-32 Architectures Software Developer's Manual, volume 2: CPUID leaves 1 and 7 and XGETBV, for the run-time check of `src/tls/aead.zig`.

## QUIC and HTTP/3

- RFC 9000, RFC 9001, RFC 9002, RFC 9114, and RFC 9204.
- quic-interop-runner, https://github.com/quic-interop/quic-interop-runner. The interop gate.
- The QPACK interop corpus, https://github.com/qpackers/qifs.

## Formats, compression, and crypto

- RFC 4180 (CSV), TOML 1.0 and `toml-test` (https://github.com/toml-lang/toml-test), the MessagePack specification, RFC 8949 (CBOR), RFC 4648 (base encodings).
- RFC 1950, 1951, 1952 (zlib, deflate, gzip), RFC 8878 (zstd).
- NIST CAVP test vectors, the BLAKE3 test vectors (https://github.com/BLAKE3-team/BLAKE3), RFC 4231, RFC 9106 (argon2).
- FIPS 180-4 (SHA-2), RFC 2104 (HMAC), RFC 4231 (the HMAC vectors), RFC 8032 (Ed25519), RFC 6979 (deterministic ECDSA, the test vector of P-256 with SHA-256), FIPS 186-5 (ECDSA), SEC 1 (the forms of a point).

**How ztcl uses them:** `ztcl::crypto` (`src/crypto/cmd.zig`) calls `std.crypto.hash.sha2`, `std.crypto.auth.hmac.sha2`, `std.crypto.sign.Ed25519` and `std.crypto.sign.ecdsa.EcdsaP256Sha256` of the Zig standard library. `src/crypto/tests.zig` has the vectors of RFC 8032 (tests 1 and 2) and of RFC 6979 (appendix A.2.5, the message "sample" with SHA-256).

## Cloud API models

- The AWS service models of botocore (`service-2.json`, `paginators-1.json`, and `waiters-2.json`), https://github.com/boto/botocore. **License:** Apache-2.0.

**How ztcl uses it:** `tools/gen/cloud-models.tcl` reads the model files that a caller gives and writes the table `ztcl-cloud-table 1` (`docs/dev/cloud-table.md`). The tables of ec2, s3, and sts in `src/cloud/models/aws/` come from the files of botocore 1.45.6 that `tools/gen/cloud-models/SOURCES` lists. They have the names and the forms of the operations and no documentation text. The license and the changes are in `licenses/botocore.txt`. The repository has no model file, only the small fixture in `tools/gen/cloud-models/fixture/`, and no code of botocore.

- The API references of Amazon EC2, IAM, Systems Manager, and Amazon S3, https://docs.aws.amazon.com, and the AWS protocol pages of Smithy, https://smithy.io/2.0/aws/protocols/.

**How ztcl uses them:** the tests of `src/cloud/proto_*.zig` have sample requests and answers of these pages, each with its address.

## Time

- The IANA time zone database, https://www.iana.org/time-zones. `tzdata.zi` and the TZif format of RFC 8536. **License:** public domain.

## SQLite

- SQLite, https://sqlite.org: the amalgamation, the manual page of the Tcl interface, the documentation of the VFS, `SQLITE_OS_OTHER`, and `SQLITE_CONFIG_MALLOC`, and the test files. **License:** public domain.

**How ztcl uses it:** a build with `-Dmod-sqlite=true` fetches the amalgamation of SQLite 3.54.1 (`sqlite-amalgamation-3540100.zip`, with its hash in `build.zig.zon`) and compiles `sqlite3.c` with no change. The owner approved it as a dependency on 2026-12-02 (ztcl#1218). The notice is in `licenses/sqlite.txt`. The VFS, the allocator, and the C functions of the object are Zig code of ztcl (`src/sqlite/`), written from the documentation of SQLite. The `sqlite3` command follows the manual page of the Tcl interface. ztcl has no code of `tclsqlite.c`.

## DuckDB

- DuckDB, https://duckdb.org and https://github.com/duckdb/duckdb: the C API (`duckdb.h`), the settings of the configuration, and the release file `libduckdb-src.zip` of version 1.5.6. **License:** MIT.

**How ztcl uses it:** only the design of issue 1248 ([duckdb.md](../dev/duckdb.md)) uses it, with measures of a compile of the release file outside the repository. ztcl has no code of DuckDB.
