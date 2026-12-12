//! Commands of ztcl in Rust (ztcl#2379).
//!
//! `ztcl build` compiles a crate of a project to `wasm32-wasip1`, puts
//! the module in the program, and loads it at start with the wasm
//! engine of ztcl, as a C package of `ztcl::wasm package`. This crate is
//! the side of the module: it speaks the ABI of those packages
//! (`src/wasmrt/cext.zig`) and exports `ztcl_sdk_text`, so each value
//! crosses as text.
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
    buf: Vec<u8>,
    args: Vec<Arg>,
    result: Vec<u8>,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::new(State::default());
}

// The record of the reply lives at a fixed address: the host reads it
// after each call and writes it after each import.
static mut REPLY: Arg = EMPTY;
static mut RESULT: Arg = EMPTY;

#[link(wasm_import_module = "ztcl")]
extern "C" {
    fn cmd_create(handle: u32, id: u32, name: *const u8, len: usize) -> i32;
    #[link_name = "eval"]
    fn ztcl_eval(handle: u32, script: *const u8, len: usize, flags: i32) -> i32;
}

extern "Rust" {
    /// The registration of the crate of the user, from `commands!`.
    fn __ztcl_sdk_register();
}

/// The handle of the interp of the module.
const INTERP: u32 = 1;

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

unsafe fn text_of(a: &Arg) -> String {
    if a.len == 0 {
        return String::new();
    }
    let s = std::slice::from_raw_parts(a.bits as usize as *const u8, a.len as usize);
    from_tcl(s)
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
    let t = to_tcl(&full);
    unsafe {
        cmd_create(INTERP, id, t.as_ptr(), t.len());
    }
}

/// Runs a Tcl script in the interpreter and gives its result.
pub fn eval(script: &str) -> Result<String, String> {
    let t = to_tcl(script);
    let code = unsafe { ztcl_eval(INTERP, t.as_ptr(), t.len(), 0) };
    let text = unsafe { text_of(&*std::ptr::addr_of!(REPLY)) };
    if code == 0 {
        Ok(text)
    } else {
        Err(text)
    }
}

/// Registers each function under its own name: `commands!(greet, add)`.
#[macro_export]
macro_rules! commands {
    ($($f:ident),* $(,)?) => {
        #[no_mangle]
        fn __ztcl_sdk_register() {
            $( $crate::register(stringify!($f), $f); )*
        }
    };
}

#[no_mangle]
pub extern "C" fn ztcl_sdk_text() {}

#[no_mangle]
pub extern "C" fn ztcl_cext_reply() -> *mut Arg {
    std::ptr::addr_of_mut!(REPLY)
}

#[no_mangle]
pub extern "C" fn ztcl_cext_buf(len: usize) -> *mut u8 {
    STATE.with(|s| {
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
    STATE.with(|s| {
        let mut s = s.borrow_mut();
        let n = argc.max(1);
        if s.args.len() < n {
            s.args.resize(n, EMPTY);
        }
        s.args.as_mut_ptr()
    })
}

/// Sets the record `r` to the text `t`, which `keep` holds.
unsafe fn set_text(r: *mut Arg, keep: &mut Vec<u8>, t: &str) {
    *keep = to_tcl(t);
    *r = Arg { kind: 0, len: keep.len() as u32, bits: keep.as_ptr() as usize as u64 };
}

#[no_mangle]
pub extern "C" fn ztcl_cext_dispatch(id: u32, argc: usize) -> i32 {
    // The words leave the buffer before the command runs: an eval in it
    // writes the buffer again. Word 0 is the name of the command.
    let words: Vec<String> = STATE.with(|s| {
        let s = s.borrow();
        s.args[..argc].iter().map(|a| unsafe { text_of(a) }).collect()
    });
    let refs: Vec<&str> = words.iter().skip(1).map(|w| w.as_str()).collect();
    // The command runs with no borrow of the state, so it can register
    // and eval.
    // The closure stays where its box put it, also when the list grows.
    let f: *const dyn Fn(&[&str]) -> Result<String, String> = STATE.with(|s| &*s.borrow().commands[id as usize] as *const _);
    let r = unsafe { (*f)(&refs) };
    let (code, text) = match r {
        Ok(t) => (0, t),
        Err(t) => (1, t),
    };
    STATE.with(|s| unsafe {
        let mut s = s.borrow_mut();
        set_text(std::ptr::addr_of_mut!(REPLY), &mut s.reply, &text);
    });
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
    STATE.with(|s| unsafe {
        let mut s = s.borrow_mut();
        set_text(std::ptr::addr_of_mut!(RESULT), &mut s.result, "");
    });
    0
}
