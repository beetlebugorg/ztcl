# Module `sqlite3`

`sqlite3` opens an SQLite database and makes a command for it. The command follows the Tcl binding of SQLite, so a script for tclsh with `sqlite3` runs in ztcl.

```tcl
sqlite3 db :memory:
db eval {CREATE TABLE notes(id INTEGER PRIMARY KEY, text TEXT)}
set text "Buy milk"
db eval {INSERT INTO notes(text) VALUES ($text)}
db eval {SELECT id, text FROM notes} {
    puts "$id: $text"
}
db close
```

The command is in a build with the module sqlite (`zig build -Dmod-sqlite=true`). It exists when the embedder turns on the capability `sqlite`, and it is absent otherwise. A child interp has it only when its parent has it. The `ztcl` program turns it on with `--allow sqlite`.

## Files and the sandbox

- A database in memory (`:memory:` or an empty file name) needs only the capability `sqlite`.
- A file of a database needs the capability `file` too. The file stays inside the root folder of the interpreter, as for `open`.
- With no `file`, SQL cannot `ATTACH` a database.

## Values

A `$name`, `:name`, or `@name` in the SQL text binds the Tcl variable `name`. The value goes to SQLite as data, never as SQL text, so a quote in a value is safe.

| Tcl value | SQL value |
|---|---|
| An integer | `INTEGER` |
| A double | `REAL` |
| A byte array, or a value of `@name` | `BLOB` |
| Other text | `TEXT` |
| A variable that does not exist | `NULL` |

A column gives an integer, a double, a byte array, or text. A `NULL` gives the text of `db nullvalue`, by default an empty string.

## Limits

- The compute limit: SQLite pays one compute unit for each 1000 steps of its virtual machine. At the limit, the query stops with the error of the limit.
- The memory limit: SQLite allocates from the heap of the interpreter, so its memory counts.
- An SQL text has at most 1,000,000 bytes, a table at most 2,000 columns, and an expression a depth of at most 1,000.

## Methods

| Method | What it does |
|---|---|
| `db eval SQL ?ARRAY? ?SCRIPT?` | Runs SQL. With no script, gives the values of the rows as a list. With a script, runs it for each row. |
| `db onecolumn SQL` | Gives the first column of the first row. |
| `db exists SQL` | Gives 1 when SQL gives a row. |
| `db transaction ?TYPE? SCRIPT` | Runs SCRIPT in a transaction, with a rollback at an error. |
| `db function NAME ?-argcount N? ?-deterministic? SCRIPT` | Makes an SQL function from a Tcl command prefix. |
| `db changes`, `db total_changes` | Give the counts of changed rows. |
| `db last_insert_rowid` | Gives the rowid of the last insert. |
| `db nullvalue ?TEXT?` | Sets or gives the text of NULL. |
| `db timeout MS` | Sets the wait for a lock. |
| `db cache flush`, `db cache size N` | Empties or sizes the cache of prepared statements. |
| `db progress N SCRIPT` | Runs SCRIPT each N steps of the virtual machine. |
| `db interrupt` | Stops the query that runs. |
| `db errorcode` | Gives the SQLite code of the last error. |
| `db version` | Gives the version of SQLite. |
| `db close` | Closes the database and deletes the command. |

The other methods of the Tcl binding, such as `backup`, `copy`, and `incrblob`, give the error "not in ztcl yet". The [command reference](../reference/README.md) has an example of each method.
