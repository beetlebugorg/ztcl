//! Commands of ztcl in Rust (ztcl#2379).
//!
//! `ztcl build` compiles a crate of a project to `wasm32-wasip1`, puts
//! the module in the program, and loads it at start with the wasm
//! engine of ztcl, as a C package of `ztcl::wasm package`. This crate is
//! the side of the module: it speaks the ABI of those packages
//! (`src/wasmrt/cext.zig`) and exports `ztcl_sdk_text`, so each value
//! crosses as text.
//!
//! In the mode `native`, `ztcl build` compiles the crate for the target
//! of the program, as an rlib of one staticlib with the other native
//! crates, and links it into the runtime. Then this crate calls the
//! functions of the runtime (`src/native_ext.zig`) in place of the
//! imports of wasm, and exports `ztcl_native_rust_dispatch`.
//!
//! ```ignore
//! fn greet(args: &[&str]) -> Result<String, String> {
//!     match args {
//!         [name] => Ok(format!("hello {name}")),
//!         _ => Err("wrong # args: should be \"greet name\"".into()),
//!     }
//! }
//! ztcl::commands!(greet);
//! ```
//!
//! The commands go in the namespace that loads the module: `::rust`
//! for `ztcl build`, so Tcl calls `rust::greet World`. A command gets
//! its arguments with no command name.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

use std::cell::RefCell;

/// What a command gives back.
pub trait Reply {
    fn into_reply(self) -> Result<String, String>;
}

impl Reply for String {
    fn into_reply(self) -> Result<String, String> {
        Ok(self)
    }
}

impl Reply for &str {
    fn into_reply(self) -> Result<String, String> {
        Ok(self.to_string())
    }
}

impl Reply for () {
    fn into_reply(self) -> Result<String, String> {
        Ok(String::new())
    }
}

impl<T: ToString, E: ToString> Reply for Result<T, E> {
    fn into_reply(self) -> Result<String, String> {
        self.map(|v| v.to_string()).map_err(|e| e.to_string())
    }
}

type Command = Box<dyn Fn(&[&str]) -> Result<String, String>>;

#[derive(Default)]
struct State {
    commands: Vec<Command>,
    reply: Vec<u8>,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::new(State::default());
}

/// Text of Rust as the modified UTF-8 of Tcl: U+0000 is C0 80.
fn to_tcl(s: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(s.len());
    for &b in s.as_bytes() {
        if b == 0 {
            out.extend_from_slice(&[0xc0, 0x80]);
        } else {
            out.push(b);
        }
    }
    out
}

/// Text of Tcl as a String of Rust.
fn from_tcl(b: &[u8]) -> String {
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == 0xc0 && i + 1 < b.len() && b[i + 1] == 0x80 {
            out.push(0);
            i += 2;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Registers a command under `name` in the namespace that loads the
/// module.
pub fn register<F, R>(name: &str, f: F)
where
    F: Fn(&[&str]) -> R + 'static,
    R: Reply,
{
    let id = STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.commands.push(Box::new(move |a| f(a).into_reply()));
        (s.commands.len() - 1) as u32
    });
    let ns = eval("namespace current").unwrap_or_default();
    let full = if name.starts_with("::") {
        name.to_string()
    } else if ns == "::" {
        format!("::{name}")
    } else {
        format!("{ns}::{name}")
    };
    host::cmd_create(id, &to_tcl(&full));
}

/// Runs a Tcl script in the interpreter and gives its result.
pub fn eval(script: &str) -> Result<String, String> {
    let (code, text) = host::eval(&to_tcl(script));
    if code == 0 {
        Ok(text)
    } else {
        Err(text)
    }
}

/// Runs the command `id` with the words `words` (with no command name),
/// and keeps the text of its reply. Gives the code and the reply.
fn dispatch(id: u32, words: Vec<String>) -> (i32, *const u8, usize) {
    let refs: Vec<&str> = words.iter().map(|w| w.as_str()).collect();
    // The command runs with no borrow of the state, so it can register
    // and eval. The closure stays where its box put it, also when the
    // list grows.
    let f: *const dyn Fn(&[&str]) -> Result<String, String> = STATE.with(|s| &*s.borrow().commands[id as usize] as *const _);
    // A panic of the command is an error of Tcl in the mode native,
    // where the program has unwinding; in wasm a panic stops the module.
    let r = match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe { (*f)(&refs) })) {
        Ok(r) => r,
        Err(p) => {
            let m = p.downcast_ref::<&str>().map(|s| s.to_string()).or_else(|| p.downcast_ref::<String>().cloned()).unwrap_or_default();
            Err(format!("the command panicked: {m}"))
        }
    };
    let (code, text) = match r {
        Ok(t) => (0, t),
        Err(t) => (1, t),
    };
    STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.reply = to_tcl(&text);
        (code, s.reply.as_ptr(), s.reply.len())
    })
}

/// Registers each function under its own name: `commands!(greet, add)`.
#[macro_export]
macro_rules! commands {
    ($($f:ident),* $(,)?) => {
        /// The registration of the commands of the crate.
        pub fn __ztcl_register() {
            $( $crate::register(stringify!($f), $f); )*
        }
        #[cfg(target_family = "wasm")]
        #[no_mangle]
        fn __ztcl_sdk_register() {
            __ztcl_register()
        }
        /// The start of the crate in a program of the mode native.
        #[cfg(not(target_family = "wasm"))]
        #[doc(hidden)]
        pub fn __ztcl_native_init(ip: *mut ::std::ffi::c_void) -> i32 {
            $crate::__native_init(ip, __ztcl_register)
        }
    };
}

#[cfg(target_family = "wasm")]
mod host {
    //! The wasm mode: the imports of the module `ztcl`, and the exports
    //! of a C package of `ztcl::wasm package`.
    use super::*;

    /// A value that crosses the boundary: the layout of `Arg` of
    /// `src/cext/host.zig`. Kind 0 is text: `bits` is its address.
    #[repr(C)]
    #[derive(Clone, Copy)]
    pub struct Arg {
        kind: u32,
        len: u32,
        bits: u64,
    }

    const EMPTY: Arg = Arg { kind: 0, len: 0, bits: 0 };

    #[derive(Default)]
    struct Bufs {
        buf: Vec<u8>,
        args: Vec<Arg>,
        result: Vec<u8>,
    }

    thread_local! {
        static BUFS: RefCell<Bufs> = RefCell::new(Bufs::default());
    }

    // The record of the reply lives at a fixed address: the host reads it
    // after each call and writes it after each import.
    static mut REPLY: Arg = EMPTY;
    static mut RESULT: Arg = EMPTY;

    #[link(wasm_import_module = "ztcl")]
    extern "C" {
        #[link_name = "cmd_create"]
        fn ztcl_cmd_create(handle: u32, id: u32, name: *const u8, len: usize) -> i32;
        #[link_name = "eval"]
        fn ztcl_eval(handle: u32, script: *const u8, len: usize, flags: i32) -> i32;
    }

    extern "Rust" {
        /// The registration of the crate of the user, from `commands!`.
        fn __ztcl_sdk_register();
    }

    /// The handle of the interp of the module.
    const INTERP: u32 = 1;

    pub fn cmd_create(id: u32, name: &[u8]) {
        unsafe {
            ztcl_cmd_create(INTERP, id, name.as_ptr(), name.len());
        }
    }

    pub fn eval(script: &[u8]) -> (i32, String) {
        let code = unsafe { ztcl_eval(INTERP, script.as_ptr(), script.len(), 0) };
        (code, unsafe { text_of(&*std::ptr::addr_of!(REPLY)) })
    }

    unsafe fn text_of(a: &Arg) -> String {
        if a.len == 0 {
            return String::new();
        }
        let s = std::slice::from_raw_parts(a.bits as usize as *const u8, a.len as usize);
        from_tcl(s)
    }

    #[no_mangle]
    pub extern "C" fn ztcl_sdk_text() {}

    #[no_mangle]
    pub extern "C" fn ztcl_cext_reply() -> *mut Arg {
        std::ptr::addr_of_mut!(REPLY)
    }

    #[no_mangle]
    pub extern "C" fn ztcl_cext_buf(len: usize) -> *mut u8 {
        BUFS.with(|s| {
            let mut s = s.borrow_mut();
            let n = len.max(1);
            if s.buf.len() < n {
                s.buf.resize(n, 0);
            }
            s.buf.as_mut_ptr()
        })
    }

    #[no_mangle]
    pub extern "C" fn ztcl_cext_args(argc: usize) -> *mut Arg {
        BUFS.with(|s| {
            let mut s = s.borrow_mut();
            let n = argc.max(1);
            if s.args.len() < n {
                s.args.resize(n, EMPTY);
            }
            s.args.as_mut_ptr()
        })
    }

    #[no_mangle]
    pub extern "C" fn ztcl_cext_dispatch(id: u32, argc: usize) -> i32 {
        // The words leave the buffer before the command runs: an eval in
        // it writes the buffer again. Word 0 is the name of the command.
        let words: Vec<String> = BUFS.with(|s| {
            let s = s.borrow();
            s.args[1..argc].iter().map(|a| unsafe { text_of(a) }).collect()
        });
        let (code, p, n) = dispatch(id, words);
        unsafe {
            *std::ptr::addr_of_mut!(REPLY) = Arg { kind: 0, len: n as u32, bits: p as usize as u64 };
        }
        code
    }

    #[no_mangle]
    pub extern "C" fn ztcl_cext_interp(handle: u32) -> u32 {
        handle
    }

    #[no_mangle]
    pub extern "C" fn ztcl_cext_result(_ip: u32) -> *mut Arg {
        std::ptr::addr_of_mut!(RESULT)
    }

    /// The init function of the package: registers the commands of the
    /// crate.
    #[no_mangle]
    pub extern "C" fn Ztcl_Init(_ip: u32) -> i32 {
        unsafe { __ztcl_sdk_register() };
        BUFS.with(|s| {
            let s = s.borrow();
            unsafe {
                *std::ptr::addr_of_mut!(RESULT) = Arg { kind: 0, len: 0, bits: s.result.as_ptr() as usize as u64 };
            }
        });
        0
    }
}

#[cfg(not(target_family = "wasm"))]
mod host {
    //! The mode native: the functions of the runtime
    //! (`src/native_ext.zig`).
    use super::*;
    use std::cell::Cell;
    use std::ffi::c_void;

    /// A text of the boundary.
    #[repr(C)]
    pub struct Text {
        ptr: *const u8,
        len: usize,
    }

    extern "C" {
        fn ztcl_native_cmd_create(ip: *mut c_void, id: u32, name: *const u8, len: usize) -> i32;
        fn ztcl_native_eval(ip: *mut c_void, script: *const u8, len: usize, out: *mut Text) -> i32;
    }

    thread_local! {
        /// The interp of the init or the command that runs.
        static IP: Cell<*mut c_void> = const { Cell::new(std::ptr::null_mut()) };
    }

    /// Runs `f` with `ip` as the interp of the calls to the runtime.
    fn with_ip<T>(ip: *mut c_void, f: impl FnOnce() -> T) -> T {
        let saved = IP.with(|c| c.replace(ip));
        let r = f();
        IP.with(|c| c.set(saved));
        r
    }

    pub fn cmd_create(id: u32, name: &[u8]) {
        unsafe {
            ztcl_native_cmd_create(IP.with(|c| c.get()), id, name.as_ptr(), name.len());
        }
    }

    pub fn eval(script: &[u8]) -> (i32, String) {
        let mut out = Text { ptr: std::ptr::null(), len: 0 };
        let code = unsafe { ztcl_native_eval(IP.with(|c| c.get()), script.as_ptr(), script.len(), &mut out) };
        let text = if out.ptr.is_null() { String::new() } else { from_tcl(unsafe { std::slice::from_raw_parts(out.ptr, out.len) }) };
        (code, text)
    }

    /// Runs the registration `f` of a crate in the interp `ip`: the
    /// init function of the staticlib that `ztcl build` makes calls it.
    pub fn init(ip: *mut c_void, f: fn()) -> i32 {
        with_ip(ip, f);
        0
    }

    #[no_mangle]
    pub extern "C" fn ztcl_native_rust_dispatch(ip: *mut c_void, id: u32, argc: u32, argv: *const Text, out: *mut Text) -> i32 {
        let words: Vec<String> = (1..argc as usize)
            .map(|i| unsafe {
                let t = &*argv.add(i);
                if t.ptr.is_null() { String::new() } else { from_tcl(std::slice::from_raw_parts(t.ptr, t.len)) }
            })
            .collect();
        let (code, p, n) = with_ip(ip, || dispatch(id, words));
        unsafe {
            *out = Text { ptr: p, len: n };
        }
        code
    }
}

/// For the staticlib that `ztcl build` makes in the mode native: runs
/// the registration of a crate in the interp `ip`.
#[cfg(not(target_family = "wasm"))]
#[doc(hidden)]
pub fn __native_init(ip: *mut std::ffi::c_void, f: fn()) -> i32 {
    host::init(ip, f)
}
