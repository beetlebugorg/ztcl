# The command reference: sqlite3. The format is in
# docs/dev/reference-format.md.

command sqlite3 {
    area ztcl
    since 1.0.0-beta.13
    capability sqlite
    module sqlite
    flags {--allow sqlite}
    page modules/sqlite/
    synopsis {sqlite3 DB ?FILE? ?-readonly BOOLEAN? ?-create BOOLEAN?}
    synopsis {sqlite3 -version}
    summary {Opens an SQLite database and makes a command for it.}
    description {
        `sqlite3` opens the database FILE and makes the command DB. The methods of DB run SQL, such as `DB eval`, `DB transaction`, and `DB close`. The command follows the Tcl binding of SQLite. An empty FILE or `:memory:` opens a database in memory.

        A file of a database needs the capability `file` too, and stays inside the root folder. With no `file`, SQL cannot `ATTACH` a file.

        A `$name`, `:name`, or `@name` in SQL binds the Tcl variable `name` as a value, never as SQL text. `@name` binds the value as a BLOB. A variable that does not exist binds NULL.

        The work of SQLite counts in the compute limit: one compute unit for each 1000 steps of its virtual machine. The memory of SQLite counts in the memory limit. At a limit, the query stops with the error of the limit.

        The command is in a build with the module sqlite (`-Dmod-sqlite=true`), and an interpreter has it with the capability `sqlite`.
    }
    returns {An empty string, or the version of SQLite for `-version`.}
    see {file}
    argument DB {
        type string
        summary {The name of the new command.}
    }
    argument FILE {
        type string
        optional
        summary {The path of the database file, or `:memory:`.}
    }
    example {sqlite3 db :memory:; db eval {SELECT 1 + 2}} 3
    example {regexp {^3\.\d+\.\d+$} [sqlite3 -version]} 1
    example {sqlite3 db {}; info commands db} db
    error {sqlite3} {wrong # args: should be "sqlite3 HANDLE ?FILENAME? ?-readonly BOOLEAN? ?-create BOOLEAN? ?-vfs VFSNAME?"} {TCL WRONGARGS}
    error {sqlite3 db :memory: -fast 1} {unknown option: -fast} NONE
    subcommand eval {
        synopsis {DB eval SQL ?ARRAY? ?SCRIPT?}
        summary {Runs SQL, and gives the rows or runs a script for each row.}
        description {
            With no SCRIPT, `eval` gives a list of the values of each column of each row. With SCRIPT, `eval` sets a variable for each column with the name of the column, and runs SCRIPT for each row. With ARRAY, the values go in the array, and `ARRAY(*)` has the names of the columns. `break` and `continue` work in SCRIPT as in a loop. SQL can hold many statements.
        }
        example {
            sqlite3 db :memory:
            db eval {CREATE TABLE t(a, b); INSERT INTO t VALUES (1, 'one'), (2, 'two')}
            db eval {SELECT a, b FROM t ORDER BY a}
        } {1 one 2 two}
        example {
            sqlite3 db :memory:
            db eval {CREATE TABLE t(name)}
            set name "O'Brien"
            db eval {INSERT INTO t VALUES ($name)}
            db eval {SELECT name FROM t}
        } {O'Brien} -note {The quote binds as data.}
        example {
            sqlite3 db :memory:
            set out {}
            db eval {SELECT 1 AS n UNION SELECT 2} { lappend out [expr {$n * 10}] }
            set out
        } {10 20}
        example {
            sqlite3 db :memory:
            db eval {SELECT 1 AS x, 2 AS y} r { set sum [expr {$r(x) + $r(y)}] }
            list $r(*) $sum
        } {{x y} 3}
        error {sqlite3 db :memory:; db eval {SELECT * FROM nope}} {no such table: nope} NONE
        returns {A list of the values of the rows with no SCRIPT, else an empty string.}
    }
    subcommand onecolumn {
        synopsis {DB onecolumn SQL}
        summary {Gives the first column of the first row, or an empty string.}
        example {sqlite3 db :memory:; db onecolumn {SELECT 'a', 'b'}} a
        description {
            `onecolumn` runs SQL as `eval` does, and stops at the first row.
        }
        returns {The value of the first column of the first row, or an empty string with no row.}
        error {sqlite3 db :memory:; db onecolumn} {wrong # args: should be "db onecolumn SQL"} {TCL WRONGARGS}
    }
    subcommand exists {
        synopsis {DB exists SQL}
        summary {Gives 1 when SQL gives a row, else 0.}
        example {sqlite3 db :memory:; list [db exists {SELECT 1}] [db exists {SELECT 1 WHERE 0}]} {1 0}
        description {
            `exists` runs SQL as `eval` does, and stops at the first row.
        }
        returns {1 or 0.}
        error {sqlite3 db :memory:; db exists} {wrong # args: should be "db exists SQL"} {TCL WRONGARGS}
    }
    subcommand transaction {
        synopsis {DB transaction ?deferred|immediate|exclusive? SCRIPT}
        summary {Runs SCRIPT in a transaction: a commit at the end, or a rollback at an error.}
        description {
            In a transaction, `transaction` uses a savepoint, so the transactions can nest.
        }
        example {
            sqlite3 db :memory:
            db eval {CREATE TABLE t(x)}
            catch { db transaction { db eval {INSERT INTO t VALUES (1)}; error stop } }
            db onecolumn {SELECT count(*) FROM t}
        } 0
        returns {The result of SCRIPT.}
        error {sqlite3 db :memory:; db transaction} {wrong # args: should be "db transaction ?TRANSACTION-TYPE? SCRIPT"} {TCL WRONGARGS}
    }
    subcommand function {
        synopsis {DB function NAME ?-argcount N? ?-deterministic? SCRIPT}
        summary {Makes an SQL function that calls the command prefix SCRIPT.}
        example {sqlite3 db :memory:; db function up {string toupper}; db onecolumn {SELECT up('abc')}} ABC
        description {
            Each call of the SQL function appends its arguments to SCRIPT and runs it. The result goes back to SQL as an integer, a double, a BLOB, or text. An error of the script is an error of the SQL statement.
        }
        returns {An empty string.}
        error {sqlite3 db :memory:; db function f} {wrong # args: should be "db function NAME ?SWITCHES? SCRIPT"} {TCL WRONGARGS}
        option -argcount {
            type {integer}
            summary {Sets the count of arguments of the SQL function.}
        }
        option -deterministic {
            type {flag}
            summary {Marks the SQL function as one that gives the same result for the same arguments.}
        }
    }
    subcommand changes {
        synopsis {DB changes}
        summary {Gives the count of rows that the last statement changed.}
        example {sqlite3 db :memory:; db eval {CREATE TABLE t(x); INSERT INTO t VALUES (1), (2)}; db changes} 2
        description {
            `changes` counts the rows of the last INSERT, UPDATE, or DELETE.
        }
        returns {The count of rows.}
        error {sqlite3 db :memory:; db changes x} {wrong # args: should be "db changes"} {TCL WRONGARGS}
    }
    subcommand total_changes {
        synopsis {DB total_changes}
        summary {Gives the count of rows that changed since the open.}
        example {sqlite3 db :memory:; db eval {CREATE TABLE t(x); INSERT INTO t VALUES (1); INSERT INTO t VALUES (2)}; db total_changes} 2
        description {
            `total_changes` counts the rows of each INSERT, UPDATE, and DELETE of the connection.
        }
        returns {The count of rows.}
        error {sqlite3 db :memory:; db total_changes x} {wrong # args: should be "db total_changes"} {TCL WRONGARGS}
    }
    subcommand last_insert_rowid {
        synopsis {DB last_insert_rowid}
        summary {Gives the rowid of the last insert.}
        example {sqlite3 db :memory:; db eval {CREATE TABLE t(x); INSERT INTO t VALUES ('a')}; db last_insert_rowid} 1
        description {
            `last_insert_rowid` gives the rowid of the last INSERT of the connection.
        }
        returns {The rowid, or 0 before an insert.}
        error {sqlite3 db :memory:; db last_insert_rowid x} {wrong # args: should be "db last_insert_rowid"} {TCL WRONGARGS}
    }
    subcommand nullvalue {
        synopsis {DB nullvalue ?TEXT?}
        summary {Sets or gives the text of a NULL value, by default an empty string.}
        example {sqlite3 db :memory:; db nullvalue NULL; db onecolumn {SELECT NULL}} NULL
        description {
            A NULL column gives this text in `eval` and in a call of a function.
        }
        returns {The text of NULL.}
        error {sqlite3 db :memory:; db nullvalue a b} {wrong # args: should be "db nullvalue ?NULLVALUE?"} {TCL WRONGARGS}
    }
    subcommand timeout {
        synopsis {DB timeout MS}
        summary {Sets the time that a statement waits for a lock of another connection.}
        example {sqlite3 db :memory:; db timeout 100} {}
        description {
            With 0, a statement gives an error at once when another connection holds a lock.
        }
        returns {An empty string.}
        error {sqlite3 db :memory:; db timeout} {wrong # args: should be "db timeout MILLISECONDS"} {TCL WRONGARGS}
    }
    subcommand cache {
        synopsis {DB cache flush}
        synopsis {DB cache size N}
        summary {Empties the cache of prepared statements, or sets its size (10 by default).}
        example {sqlite3 db :memory:; db cache size 20; db cache flush} {}
        description {
            The cache keeps the prepared statements of `eval`, so the same SQL text does not prepare again. A size of 0 turns the cache off.
        }
        returns {An empty string.}
        error {sqlite3 db :memory:; db cache} {wrong # args: should be "db cache option ?arg?"} {TCL WRONGARGS}
    }
    subcommand progress {
        synopsis {DB progress N SCRIPT}
        summary {Runs SCRIPT each N steps of the virtual machine, and stops the query at a true result.}
        example {
            sqlite3 db :memory:
            db progress 10 {expr 1}
            catch {db eval {WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n LIMIT 1000) SELECT count(*) FROM n}} m
            set m
        } interrupted
        description {
            The script runs in the progress handler of SQLite. With N 0 or an empty SCRIPT, `progress` removes the script. The compute limit counts the steps with or without a script.
        }
        returns {An empty string, or the script with no arguments.}
        error {sqlite3 db :memory:; db progress 10} {wrong # args: should be "db progress N CALLBACK"} {TCL WRONGARGS}
    }
    subcommand interrupt {
        synopsis {DB interrupt}
        summary {Stops the query that runs, from a callback of the query.}
        example {sqlite3 db :memory:; db interrupt} {}
        description {
            A callback of a query, such as the script of `progress` or of `function`, can stop the query with `interrupt`.
        }
        returns {An empty string.}
        error {sqlite3 db :memory:; db interrupt x} {wrong # args: should be "db interrupt"} {TCL WRONGARGS}
    }
    subcommand errorcode {
        synopsis {DB errorcode}
        summary {Gives the code of SQLite of the last error, or 0.}
        example {sqlite3 db :memory:; catch {db eval {SELECT * FROM nope}}; db errorcode} 1
        description {
            `errorcode` gives the primary result code of SQLite, such as 1 for SQLITE_ERROR.
        }
        returns {An integer code of SQLite.}
        error {sqlite3 db :memory:; db errorcode x} {wrong # args: should be "db errorcode"} {TCL WRONGARGS}
    }
    subcommand version {
        synopsis {DB version}
        summary {Gives the version of SQLite.}
        example {sqlite3 db :memory:; expr {[db version] eq [sqlite3 -version]}} 1
        description {
            `version` gives the same text as `sqlite3 -version`.
        }
        returns {The version, such as 3.54.1.}
        error {sqlite3 db :memory:; db version x} {wrong # args: should be "db version"} {TCL WRONGARGS}
    }
    subcommand close {
        synopsis {DB close}
        summary {Closes the database and deletes the command DB.}
        example {sqlite3 db :memory:; db close; info commands db} {}
        description {
            `close` finalizes each prepared statement and closes the connection. `rename DB {}` does the same.
        }
        returns {An empty string.}
        error {sqlite3 db :memory:; db close x} {wrong # args: should be "db close"} {TCL WRONGARGS}
    }
}
