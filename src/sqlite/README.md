# SQLite

This folder puts the SQLite database inside ztcl and gives it to scripts as the command `sqlite3`, with the same methods as the usual Tcl binding. SQLite itself is C code that the build downloads. The Zig code here connects it to the sandbox. A database file goes through the file rules of the interpreter, so it stays in the root folder when the embedder set one. Memory counts against the memory limit, and a long query stops at the compute limit.

It is optional. The program needs a build with `-Dmod-sqlite=true`, and the script needs the capability `sqlite`. A database in a file needs the capability `file` too.

## How it works

Follow `db eval {SELECT * FROM notes WHERE id = $id}`:

1. `sqlite3 db notes.db` ran first. `cmdSqlite3` in [cmd.zig](cmd.zig) opened the database and made the command `db`.
2. `dbCmd` receives each method of `db`. It calls `alloc.enter`, which sets the interpreter that SQLite's allocator and file code work for.
3. `runSql` reads one statement at a time from the text. `prepare` compiles it, or finds it in the cache of the connection.
4. `bind` puts the value of the Tcl variable `id` into the statement. The value never becomes part of the SQL text, so it cannot change the query.
5. `runSql` steps through the rows and returns them, or runs the script of the caller for each one.

While the query runs, SQLite calls back into Zig: `progress` in `cmd.zig` pays compute units, [vfs.zig](vfs.zig) reads and locks the file, and [alloc.zig](alloc.zig) gives it memory.

## Where to look

| To change | Open |
|---|---|
| A method of `db`, or how values convert | [cmd.zig](cmd.zig) |
| File access and locks | [vfs.zig](vfs.zig) |
| Memory | [alloc.zig](alloc.zig) |
| A function of SQLite that is missing in Zig | [c.zig](c.zig), where each one is declared by hand |
| A C function that SQLite needs at link time | [libc.zig](libc.zig), and the small headers in `include/` |
| Compile options of SQLite | `sqlite_flags` in `build.zig`. The version is in `build.zig.zon` |

## What to watch out for

- Wrap each call into SQLite with `alloc.enter` and `alloc.leave`. Without an interpreter, a file does not open and the memory does not count.
- `sqlite.init` in [sqlite.zig](sqlite.zig) has to set the allocator before SQLite starts. It must run before any other call.
- A script can run a query inside the body of another query. A statement in use is marked busy, and the inner query prepares its own.
- File locks belong to the process. Two connections in one program to the same file do not see each other's locks.
- There is no WAL mode, because the file layer has no shared memory. Databases use a rollback journal.

## How to test it

```sh
zig build sqlite-smoke -Dmod-sqlite=true
```

The tests are in [tests.zig](tests.zig) and in the `test` blocks. A plain `zig build test` leaves them out unless the build has SQLite.

## Read more

- [The module page](../../docs/modules/sqlite.md)
- [How the build works](../../docs/dev/stdlib-tasks/39-sqlite-build.md) and [the binding](../../docs/dev/stdlib-tasks/40-sqlite-binding.md)
