//! The part of the C API of SQLite that ztcl calls, declared by hand from
//! the documentation of SQLite (https://sqlite.org/c3ref/intro.html), so
//! the build needs no C header translation.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const OK = 0;
pub const ERROR = 1;
pub const BUSY = 5;
pub const NOMEM = 7;
pub const IOERR = 10;
pub const NOTFOUND = 12;
pub const CANTOPEN = 14;
pub const ROW = 100;
pub const DONE = 101;

pub const IOERR_READ = IOERR | (1 << 8);
pub const IOERR_SHORT_READ = IOERR | (2 << 8);
pub const IOERR_WRITE = IOERR | (3 << 8);
pub const IOERR_FSYNC = IOERR | (4 << 8);
pub const IOERR_TRUNCATE = IOERR | (6 << 8);
pub const IOERR_FSTAT = IOERR | (7 << 8);
pub const IOERR_UNLOCK = IOERR | (8 << 8);
pub const IOERR_RDLOCK = IOERR | (9 << 8);
pub const IOERR_DELETE = IOERR | (10 << 8);
pub const IOERR_LOCK = IOERR | (15 << 8);
pub const IOERR_CHECKRESERVEDLOCK = IOERR | (14 << 8);
pub const IOERR_DELETE_NOENT = IOERR | (23 << 8);

pub const OPEN_READONLY = 0x00000001;
pub const OPEN_READWRITE = 0x00000002;
pub const OPEN_CREATE = 0x00000004;
pub const OPEN_DELETEONCLOSE = 0x00000008;
pub const OPEN_EXCLUSIVE = 0x00000010;
pub const OPEN_MEMORY = 0x00000080;
pub const OPEN_MAIN_DB = 0x00000100;

pub const ACCESS_EXISTS = 0;

pub const LOCK_NONE = 0;
pub const LOCK_SHARED = 1;
pub const LOCK_RESERVED = 2;
pub const LOCK_PENDING = 3;
pub const LOCK_EXCLUSIVE = 4;

pub const CONFIG_MALLOC = 4;

pub const sqlite3 = opaque {};
pub const sqlite3_stmt = opaque {};

pub const File = extern struct {
    methods: ?*const IoMethods,
};

pub const IoMethods = extern struct {
    version: c_int,
    close: *const fn (*File) callconv(.c) c_int,
    read: *const fn (*File, ?*anyopaque, c_int, i64) callconv(.c) c_int,
    write: *const fn (*File, ?*const anyopaque, c_int, i64) callconv(.c) c_int,
    truncate: *const fn (*File, i64) callconv(.c) c_int,
    sync: *const fn (*File, c_int) callconv(.c) c_int,
    file_size: *const fn (*File, *i64) callconv(.c) c_int,
    lock: *const fn (*File, c_int) callconv(.c) c_int,
    unlock: *const fn (*File, c_int) callconv(.c) c_int,
    check_reserved_lock: *const fn (*File, *c_int) callconv(.c) c_int,
    file_control: *const fn (*File, c_int, ?*anyopaque) callconv(.c) c_int,
    sector_size: *const fn (*File) callconv(.c) c_int,
    device_characteristics: *const fn (*File) callconv(.c) c_int,
};

pub const Vfs = extern struct {
    version: c_int,
    file_size: c_int,
    max_pathname: c_int,
    next: ?*Vfs,
    name: [*:0]const u8,
    app_data: ?*anyopaque,
    open: *const fn (*Vfs, ?[*:0]const u8, *File, c_int, ?*c_int) callconv(.c) c_int,
    delete: *const fn (*Vfs, [*:0]const u8, c_int) callconv(.c) c_int,
    access: *const fn (*Vfs, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
    full_pathname: *const fn (*Vfs, [*:0]const u8, c_int, [*]u8) callconv(.c) c_int,
    dl_open: ?*const anyopaque = null,
    dl_error: ?*const anyopaque = null,
    dl_sym: ?*const anyopaque = null,
    dl_close: ?*const anyopaque = null,
    randomness: *const fn (*Vfs, c_int, [*]u8) callconv(.c) c_int,
    sleep: *const fn (*Vfs, c_int) callconv(.c) c_int,
    current_time: *const fn (*Vfs, *f64) callconv(.c) c_int,
    get_last_error: *const fn (*Vfs, c_int, ?[*]u8) callconv(.c) c_int,
    current_time_int64: *const fn (*Vfs, *i64) callconv(.c) c_int,
};

pub const MemMethods = extern struct {
    malloc: *const fn (c_int) callconv(.c) ?*anyopaque,
    free: *const fn (?*anyopaque) callconv(.c) void,
    realloc: *const fn (?*anyopaque, c_int) callconv(.c) ?*anyopaque,
    size: *const fn (?*anyopaque) callconv(.c) c_int,
    roundup: *const fn (c_int) callconv(.c) c_int,
    init: *const fn (?*anyopaque) callconv(.c) c_int,
    shutdown: *const fn (?*anyopaque) callconv(.c) void,
    app_data: ?*anyopaque = null,
};

pub extern fn sqlite3_config(op: c_int, ...) c_int;
pub extern fn sqlite3_initialize() c_int;
pub extern fn sqlite3_vfs_register(vfs: *Vfs, make_default: c_int) c_int;
pub extern fn sqlite3_open_v2(name: [*:0]const u8, db: *?*sqlite3, flags: c_int, vfs: ?[*:0]const u8) c_int;
pub extern fn sqlite3_close_v2(db: ?*sqlite3) c_int;
pub extern fn sqlite3_exec(db: *sqlite3, sql: [*:0]const u8, cb: ?*const anyopaque, arg: ?*anyopaque, err: ?*?[*:0]u8) c_int;
pub extern fn sqlite3_errmsg(db: *sqlite3) [*:0]const u8;
pub extern fn sqlite3_prepare_v2(db: *sqlite3, sql: [*]const u8, len: c_int, stmt: *?*sqlite3_stmt, tail: ?*?[*]const u8) c_int;
pub extern fn sqlite3_step(stmt: *sqlite3_stmt) c_int;
pub extern fn sqlite3_finalize(stmt: ?*sqlite3_stmt) c_int;
pub extern fn sqlite3_column_int64(stmt: *sqlite3_stmt, col: c_int) i64;
pub extern fn sqlite3_column_text(stmt: *sqlite3_stmt, col: c_int) ?[*:0]const u8;
pub extern fn sqlite3_bind_int64(stmt: *sqlite3_stmt, idx: c_int, v: i64) c_int;
pub extern fn sqlite3_free(p: ?*anyopaque) void;
pub extern fn sqlite3_libversion() [*:0]const u8;

// The functions of the `sqlite3` command (cmd.zig).
pub const INTEGER: c_int = 1;
pub const FLOAT: c_int = 2;
pub const TEXT: c_int = 3;
pub const BLOB: c_int = 4;
pub const NULL: c_int = 5;
pub const UTF8: c_int = 1;
pub const DETERMINISTIC: c_int = 0x800;
pub const INTERRUPT: c_int = 9;
pub const LIMIT_LENGTH: c_int = 0;
pub const LIMIT_SQL_LENGTH: c_int = 1;
pub const LIMIT_COLUMN: c_int = 2;
pub const LIMIT_EXPR_DEPTH: c_int = 3;
pub const LIMIT_ATTACHED: c_int = 7;
/// The destructor argument of a bind or a result. In C it is a pointer
/// to a function, or one of two special values. It is an integer of the
/// size of a pointer here: a pointer to a function with the value -1 has
/// an address with no alignment, which Zig refuses on aarch64. The C ABI
/// passes both kinds the same way.
pub const Destructor = isize;
/// SQLITE_TRANSIENT: SQLite copies the bytes before the bind returns.
pub const TRANSIENT: Destructor = -1;

pub const sqlite3_context = opaque {};
pub const sqlite3_value = opaque {};

pub extern fn sqlite3_reset(stmt: *sqlite3_stmt) c_int;
pub extern fn sqlite3_clear_bindings(stmt: *sqlite3_stmt) c_int;
pub extern fn sqlite3_column_count(stmt: *sqlite3_stmt) c_int;
pub extern fn sqlite3_column_name(stmt: *sqlite3_stmt, col: c_int) ?[*:0]const u8;
pub extern fn sqlite3_column_type(stmt: *sqlite3_stmt, col: c_int) c_int;
pub extern fn sqlite3_column_double(stmt: *sqlite3_stmt, col: c_int) f64;
pub extern fn sqlite3_column_blob(stmt: *sqlite3_stmt, col: c_int) ?*const anyopaque;
pub extern fn sqlite3_column_bytes(stmt: *sqlite3_stmt, col: c_int) c_int;
pub extern fn sqlite3_bind_parameter_count(stmt: *sqlite3_stmt) c_int;
pub extern fn sqlite3_bind_parameter_name(stmt: *sqlite3_stmt, idx: c_int) ?[*:0]const u8;
pub extern fn sqlite3_bind_double(stmt: *sqlite3_stmt, idx: c_int, v: f64) c_int;
pub extern fn sqlite3_bind_text(stmt: *sqlite3_stmt, idx: c_int, s: [*]const u8, n: c_int, d: Destructor) c_int;
pub extern fn sqlite3_bind_blob(stmt: *sqlite3_stmt, idx: c_int, s: ?*const anyopaque, n: c_int, d: Destructor) c_int;
pub extern fn sqlite3_bind_null(stmt: *sqlite3_stmt, idx: c_int) c_int;
pub extern fn sqlite3_changes64(db: *sqlite3) i64;
pub extern fn sqlite3_total_changes64(db: *sqlite3) i64;
pub extern fn sqlite3_last_insert_rowid(db: *sqlite3) i64;
pub extern fn sqlite3_get_autocommit(db: *sqlite3) c_int;
pub extern fn sqlite3_busy_timeout(db: *sqlite3, ms: c_int) c_int;
pub extern fn sqlite3_interrupt(db: *sqlite3) void;
pub extern fn sqlite3_errcode(db: *sqlite3) c_int;
pub extern fn sqlite3_limit(db: *sqlite3, id: c_int, v: c_int) c_int;
pub extern fn sqlite3_progress_handler(db: *sqlite3, n: c_int, f: ?*const fn (?*anyopaque) callconv(.c) c_int, ctx: ?*anyopaque) void;
pub extern fn sqlite3_create_function_v2(
    db: *sqlite3,
    name: [*:0]const u8,
    nargs: c_int,
    flags: c_int,
    ctx: ?*anyopaque,
    f: ?*const fn (*sqlite3_context, c_int, [*]?*sqlite3_value) callconv(.c) void,
    step: ?*const anyopaque,
    final: ?*const anyopaque,
    destroy: ?*const fn (?*anyopaque) callconv(.c) void,
) c_int;
pub extern fn sqlite3_user_data(ctx: *sqlite3_context) ?*anyopaque;
pub extern fn sqlite3_value_type(v: ?*sqlite3_value) c_int;
pub extern fn sqlite3_value_int64(v: ?*sqlite3_value) i64;
pub extern fn sqlite3_value_double(v: ?*sqlite3_value) f64;
pub extern fn sqlite3_value_text(v: ?*sqlite3_value) ?[*:0]const u8;
pub extern fn sqlite3_value_blob(v: ?*sqlite3_value) ?*const anyopaque;
pub extern fn sqlite3_value_bytes(v: ?*sqlite3_value) c_int;
pub extern fn sqlite3_result_int64(ctx: *sqlite3_context, v: i64) void;
pub extern fn sqlite3_result_double(ctx: *sqlite3_context, v: f64) void;
pub extern fn sqlite3_result_text(ctx: *sqlite3_context, s: [*]const u8, n: c_int, d: Destructor) void;
pub extern fn sqlite3_result_blob(ctx: *sqlite3_context, s: ?*const anyopaque, n: c_int, d: Destructor) void;
pub extern fn sqlite3_result_null(ctx: *sqlite3_context) void;
pub extern fn sqlite3_result_error(ctx: *sqlite3_context, s: [*]const u8, n: c_int) void;
