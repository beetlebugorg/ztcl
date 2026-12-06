# A DuckDB module

This page is the design of issue 1248: DuckDB in ztcl as an optional module, `ztcl::duckdb`, beside the module sqlite. The first user is the document database of Flight Manual: the pages, the headings, the links, the commands, and the search of a docs site. This page changes no code. No code of the module goes in before the owner approves this page.

## Summary

- DuckDB 1.5.6 builds with `zig c++` for Linux on x86_64 with no change of the source. A test program opens a database in memory and runs a query.
- The cost is large: the object is 22,036,209 bytes of code, and a stripped test program is 22,890,632 bytes (7,840,480 bytes with `gzip -9`). The compile of the one source file uses 687 s and 4.9 GB of memory.
- The release file of DuckDB has no extension. `core_functions`, `json`, `parquet`, and `fts` are not in it, so a plain `select [1, 2]` fails. A useful module needs a build of DuckDB from its source tree with these extensions linked in.
- DuckDB 2.0 ships no amalgamation. The build must follow the source tree of DuckDB, or ztcl stays on the 1.5 line.
- The build for wasm32 fails with 58 errors: the code of DuckDB for sockets, file locks, clocks, signals, semaphores, and the terminal has no form for WASI, and some code expects a 64-bit `size_t`. DuckDB-Wasm uses Emscripten and its own patches.
- The recommendation: SQLite with FTS5 for the search in the browser (909,888 bytes raw, 384,979 bytes with gzip, from flight-manual#11). DuckDB is an option of the command-line builds only, if the owner accepts the size. Each point below is open for a decision of the owner.

## Method

- Date: 2026-12-02. Zig 0.17.0 on Linux x86_64. DuckDB 1.5.6, the file `libduckdb-src.zip` of the release on GitHub (SHA-256 `0e358481ffb1188a8eb48a844cdcefae130ffb520f467143f8b8c14972e39518`): `duckdb.cpp` (25,758,129 bytes, 657,037 lines), `duckdb.hpp`, and `duckdb.h`. The source stays in a cache folder outside the repository.
- Linux: `zig c++ -target x86_64-linux-musl -Os -Wno-date-time -c duckdb.cpp`, under a cap of 6 GB of memory. The time and the peak memory come from `getrusage` of the child process. The test program (`duckdb_open`, `duckdb_query`, `duckdb_value_varchar`) is linked with `zig c++ -s`.
- wasm32: `zig build-obj -target wasm32-wasi -mcpu=generic+atomics+bulk_memory -fno-single-threaded -OReleaseSmall -lc -lc++ -D_WASI_EMULATED_MMAN -fsyntax-only -ferror-limit=0`. With one thread, the libc++ of Zig for wasm32 has no `std::mutex`, and DuckDB uses it in its headers.

## The build

| Target | Result | Time | Peak memory | Size |
|---|---|---|---|---|
| x86_64-linux-musl, `-Os` | builds, runs | 687 s | 4.9 GB | object: text 22,036,209 bytes; stripped test program 22,890,632 bytes, 7,840,480 with gzip |
| wasm32-wasi | 58 errors | | | |
| macOS, Windows | not measured | | | |

Facts of the build:

- The peak memory of 4.9 GB is above the cap of 4 GB of the commands of AGENTS.md. A build with the module needs a cap of 6 GB, and CI runners with 7 GB of memory build it with no other job at the same time.
- One source file of 25 MB is one compile unit. `zig build` cannot run it in parallel, so it sets the time of each build with the module. A build from the source tree has many files and can run in parallel.
- `duckdb.cpp` uses `__DATE__` and `__TIME__` for the seed of its random generator (line 97642). Zig makes this an error (`-Werror=date-time`), because the output is not reproducible. The build needs `-Wno-date-time` or a fixed value of the macros. The fixed value also gives a reproducible object.
- The object needs 379 symbols from outside. They include `dlopen`, `socket`, `connect`, `getaddrinfo`, `getenv`, `getpwuid`, `pthread_create`, `mmap`, `fopen`, and `syscall`. ztcl links no C library for SQLite (`src/sqlite/libc.zig`). For DuckDB that is not practical: it is C++ with exceptions and threads, and needs libc++ and a libc. So the module links the musl libc and the libc++ of Zig, and the sandbox cannot rest on the absence of a symbol.

The wasm32 errors, in groups:

| Group | Errors | What it is |
|---|---|---|
| Sockets | 20 | `socket`, `connect`, `bind`, `listen`, `setsockopt`, `sockaddr_un`, and cpp-httplib, which stops on a 32-bit target: the HTTP client for the download of extensions. |
| 32-bit | 14 | Pointer, shift, and conversion faults of code that expects a 64-bit `size_t`. |
| Clocks | 10 | `clock()`, which WASI does not have. |
| File locks | 6 | `F_SETLK`, `F_RDLCK`, `F_WRLCK`, `F_GETLK` of the file system of DuckDB. |
| Other | 8 | Signals (`SIGPIPE`), the semaphore of the concurrent queue, `sched_getcpu`, and the terminal size. |
| Flags | 1 | `-c` with `-fsyntax-only`, a fault of the command of the measure. |

With `-D_WASI_EMULATED_MMAN`, `mmap` compiles. Without it, `mmap`, `mlock`, and `munlock` fail too.

A wasm build needs patches of DuckDB or a C layer for each group. It is not a small task, and each new version of DuckDB can break the patches.

## The capability

- A new capability `duckdb`, off by default, as `sqlite`. A test proves that it is absent in the default interpreter, the library, and each wasm build.
- A database in memory needs only `duckdb`. A file also needs `file`.
- The files: DuckDB has its own C++ file system (`FileSystem`). The module gives it a subclass that opens each path through `fsroot.zig` and the root folder of the interpreter, as `src/sqlite/vfs.zig` does for SQLite. The settings `enable_external_access = false` with `allowed_directories` are a second line, not the rule: the subclass is the rule.
- No extension load: `autoinstall_known_extensions = false`, `autoload_known_extensions = false`, `allow_unsigned_extensions = false`, and then `lock_configuration = true`, so a script cannot change them. The build leaves out `httpfs`.
- No network: the build sets `DUCKDB_DISABLE_EXTENSION_LOAD` and links no code of the HTTP client, if the build of the source tree can leave it out. Else the socket symbols of the object go to stubs that fail.
- `COPY ... TO` and `EXPORT DATABASE` go through the same file system, so a path outside the root fails.
- The memory: DuckDB takes an `Allocator` with allocate, free, and reallocate functions in its C++ config. The module gives it the allocator of the interpreter, so the memory limit applies. The setting `memory_limit` follows the limit too, so that DuckDB spills or fails before the hard cap. The buffer manager can write temporary files: `temp_directory` is set to an empty value, or to a folder below the root.
- The compute limit: DuckDB has `duckdb_interrupt` and `duckdb_query_progress`. A query runs in chunks. The module counts compute units for each chunk that it reads from the result, and calls `duckdb_interrupt` from a check of the limit. A query that runs long with no chunk (a large sort) needs a timer thread that checks the limit of the interpreter. This is the weak part of the design: the compute limit becomes a check in time steps, not an exact count, so rule 4 of the determinism of compute units does not hold for a query of DuckDB.
- The threads: DuckDB runs a query on several threads by default. The module sets `threads = 1`, so a result does not depend on the machine.

## The interface

The same shape as `ztcl::sqlite` (ztcl#1218), so that a script can change the engine with small edits:

```tcl
package require ztcl::duckdb
ztcl::duckdb open db docs.duckdb
db eval {create table page (path text, title text)}
db eval {insert into page values ($path, $title)}
db eval {select path, title from page order by path} row {
    puts "$row(path) $row(title)"
}
db close
```

- `open`, `close`, `eval` with a script for each row, values bound from Tcl variables (never text put into SQL), `onecolumn`, `exists`, `transaction`, and `changes`, as in the module sqlite.
- Types: `BOOLEAN` and the integers give Tcl integers, `HUGEINT` a big integer, `DOUBLE` a double, `DECIMAL` a decimal string, `VARCHAR` a string, `BLOB` a byte array, a date or a time an ISO 8601 string, `LIST` and `ARRAY` a Tcl list, `STRUCT` a dict, `MAP` a dict, and `NULL` the value of `-null`.
- A table function of DuckDB that reads a Tcl list or dict is a later step.

## What it gives over SQLite

The measure with the data of Flight Manual needs a build with `core_functions`, `json`, and `fts`. The file of the release has none of them, so this design has no measured example yet. The points to measure, after the owner approves a build from the source tree:

- Analytic queries over the links and the headings of the ztcl site (982 pages): the time of a group by, a join, and a window function, in DuckDB and in SQLite.
- Full-text search: the `fts` extension of DuckDB against FTS5, with the same queries as the search test of Flight Manual.
- JSON and Parquet: DuckDB reads `refdoc.tcl` JSON files with `read_json`. SQLite has `json_each`.
- The size of the database file for the same data.

## Determinism

- With `threads = 1`, the order of a result with no `ORDER BY` is the order of the scan, but DuckDB does not promise it. The module docs say: use `ORDER BY`.
- The database file of DuckDB has a header with the version of the storage, and blocks that the checkpoint writes. Two builds with the same input are not proven to give the same bytes. Flight Manual must then ship a database that it makes in a fixed way (one transaction, one checkpoint), and a test compares two builds. If the bytes differ, Flight Manual compares the content and not the bytes.
- The random generator of DuckDB has a seed from `__DATE__ __TIME__` in the build, and `random()` and `uuid()` give other values in each run. The module sets `SELECT setseed(...)` from the seed of the interpreter, or leaves `random()` out.

## The size budget

| Module | Size in the `ztcl` program |
|---|---|
| `sqlite`, with FTS5 | 942,120 bytes (`docs/dev/stdlib.md`) |
| `duckdb`, core only | about 22,036,209 bytes of code, plus libc++ and the parts of musl that it needs |

A `ztcl` program with DuckDB is several times larger than the `ztcl` program of today. So `-Dmod-duckdb` stays off in each release build, and a separate program (for example a `ztcl-db` runner) can have it.

## Decisions for the owner

1. Accept the size of DuckDB in an optional build, or stop here and use SQLite for the database of Flight Manual.
2. The source: the amalgamation of DuckDB 1.5 (no extensions, no 2.x), or a build of the source tree of DuckDB 2.x with `core_functions`, `json`, `parquet`, and `fts`, as a lazy dependency with its hash.
3. The compute limit with a timer and `duckdb_interrupt`, with no exact count of compute units for a query.
4. No wasm build of DuckDB. The search in the browser uses SQLite with FTS5 (flight-manual#11).

## References

- DuckDB, https://duckdb.org, and https://github.com/duckdb/duckdb: the C API (`duckdb.h`), the settings of the configuration, the documentation of the security settings, and the release files. **License:** MIT. ztcl copies no code of DuckDB. A build with the module compiles the source of DuckDB with no change. The facts are in `docs/references/stdlib.md` with this design.
