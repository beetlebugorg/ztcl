# Fetch tools

Downloads of outside test data and source. Each download has a pinned version, and each tool checks the SHA-256 of each file. The repository has no copy of these files. The tools use `tools/lib/fetch.tcl`, which runs `curl`.

## fetch-tcl.tcl

Downloads a Tcl source release into `.tcl-src/TAG` and prints the path. The default tag is `core-8-6-16`. `./dev suite` runs it for the test files of the suite.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-tcl.tcl [TAG]
```

```text
/home/user/ztcl/.tcl-src/core-8-6-16
```

## fetch-kostya.tcl

Downloads the programs of kostya/benchmarks (MIT) into `.kostya/` and prints the path. `tools/bench/kostya.tcl` uses them.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-kostya.tcl
```

```text
/home/user/ztcl/.kostya
```

## fetch-wycheproof.tcl

Downloads the Wycheproof test sets of the TLS primitives (Apache-2.0) into `zig-out/wycheproof` and prints the folder.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-wycheproof.tcl [DIR]
zig build tls-wycheproof -- "$(zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-wycheproof.tcl)"
```

Not run here: the check `tls-wycheproof` of `./dev check` runs it. It prints the path of the folder.

## fetch-x509-limbo.tcl

Downloads `limbo.json` of x509-limbo (Apache-2.0) into `zig-out/limbo` and prints the path of the file.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-x509-limbo.tcl [DIR]
zig build tls-x509-test -- "$(zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-x509-limbo.tcl)"
```

Not run here: the check `tls-x509` of `./dev check` runs it. It prints the path of the file.

## fetch-cloud-models.tcl

Downloads the AWS model files of `tools/gen/cloud-models/SOURCES` (botocore, Apache-2.0) into `zig-out/cloud-models` and prints the folder. It has one folder for each service.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-cloud-models.tcl [DIR]
```

```text
/home/user/ztcl/zig-out/cloud-models
```

## tzdata-update.tcl

Makes the zone data of the build (`src/tzdata/zones.bin` and `src/tzdata/VERSION`) from a signed release of tzdata. It fetches tzcode and tzdata from IANA, checks each signature with the key of the tz project, builds `zic`, and packs the zones with `zig build tzpack`.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/fetch/tzdata-update.tcl VERSION
```

Not run here: it changes the files of `src/tzdata/`. VERSION is a year and a letter, for example `2026f`.
