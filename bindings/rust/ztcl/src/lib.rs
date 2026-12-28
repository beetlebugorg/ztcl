// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
//! The Rust binding of the C API of ztcl (include/ztcl.h).
//! An interpreter of Tcl with one capability, clock: no command reaches the
//! files, the network, the processes, or the environment of the host, and
//! puts goes to the writer of `set_output`. `deny` turns clock off,
//! `set_root` turns on the files of one folder, and `allow` turns on other
//! capabilities. A handle is for one thread at a time.
//!
//! Build the library with `zig build embed` and set `ZTCL_LIB_DIR` to its
//! folder (zig-out/lib).
//!
//! bindgen writes this file from src/api/ztcl.zig and
//! tools/bindgen/templates/rust/lib.rs.hbs: change those, then run
//! zig build bindgen.

use std::ffi::{c_char, c_int, c_void, CStr};
use std::fmt;
use std::io::Write;

#[repr(C)]
struct Raw {
    _private: [u8; 0],
}

type OutputFn = extern "C" fn(ctx: *mut c_void, bytes: *const c_char, len: usize);
type CommandFn = extern "C" fn(
    ctx: *mut c_void,
    h: *mut Raw,
    argc: usize,
    argv: *const *const c_char,
    lens: *const usize,
) -> c_int;

extern "C" {
    fn ztcl_new() -> *mut Raw;
    fn ztcl_delete(h: *mut Raw);
    fn ztcl_set_output(h: *mut Raw, f: Option<OutputFn>, ctx: *mut c_void);
    fn ztcl_set_error_output(h: *mut Raw, f: Option<OutputFn>, ctx: *mut c_void);
    fn ztcl_set_tcl_version(h: *mut Raw, v: *const c_char, v_len: usize) -> c_int;
    fn ztcl_set_compute_limit(h: *mut Raw, units: u64);
    fn ztcl_compute_left(h: *mut Raw) -> u64;
    fn ztcl_set_clock_precision(h: *mut Raw, microseconds: u64);
    fn ztcl_set_wait_limit(h: *mut Raw, microseconds: u64);
    fn ztcl_set_child_heap(h: *mut Raw, own: c_int);
    fn ztcl_set_mem_limit(h: *mut Raw, bytes: usize);
    fn ztcl_set_root(h: *mut Raw, dir: *const c_char, dir_len: usize) -> c_int;
    fn ztcl_allow(h: *mut Raw, names: *const c_char, names_len: usize) -> c_int;
    fn ztcl_deny(h: *mut Raw, names: *const c_char, names_len: usize) -> c_int;
    fn ztcl_eval(h: *mut Raw, script: *const c_char, script_len: usize) -> c_int;
    fn ztcl_result(h: *mut Raw, len: *mut usize) -> *const c_char;
    fn ztcl_error_info(h: *mut Raw, len: *mut usize) -> *const c_char;
    fn ztcl_set_var(h: *mut Raw, name: *const c_char, name_len: usize, value: *const c_char, value_len: usize) -> c_int;
    fn ztcl_get_var(h: *mut Raw, name: *const c_char, name_len: usize) -> c_int;
    fn ztcl_register(h: *mut Raw, name: *const c_char, name_len: usize, f: Option<CommandFn>, ctx: *mut c_void) -> c_int;
    fn ztcl_set_result(h: *mut Raw, text: *const c_char, text_len: usize);
    fn ztcl_has_jit() -> c_int;
    fn ztcl_wasm_guard_pages() -> c_int;
    fn ztcl_version() -> *const c_char;
}

/// The message of a Tcl error.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error(pub String);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

/// A writer of an output.
pub type Sink = Box<dyn Write>;

/// The function of a command of `register`. It gets the words of one
/// call, the name of the command first, and gives the result of the
/// command, or an error with the message of the Tcl error.
pub type Command = Box<dyn FnMut(&[String]) -> Result<String, Error>>;

/// One interpreter. It is for one thread at a time.
pub struct Interp {
    h: *mut Raw,
    /// The writer of `set_output`.
    set_output: Option<Box<Sink>>,
    /// The writer of `set_error_output`.
    set_error_output: Option<Box<Sink>>,
    /// The functions of `register`.
    register: Vec<Box<Command>>,
}

extern "C" fn write_out(ctx: *mut c_void, bytes: *const c_char, len: usize) {
    let sink = unsafe { &mut *(ctx as *mut Sink) };
    let data = unsafe { std::slice::from_raw_parts(bytes as *const u8, len) };
    let _ = sink.write_all(data);
}

extern "C" fn run_command(
    ctx: *mut c_void,
    h: *mut Raw,
    argc: usize,
    argv: *const *const c_char,
    lens: *const usize,
) -> c_int {
    let f = unsafe { &mut *(ctx as *mut Command) };
    let args: Vec<String> = (0..argc)
        .map(|i| {
            let p = unsafe { *argv.add(i) } as *const u8;
            let n = unsafe { *lens.add(i) };
            String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(p, n) }).into_owned()
        })
        .collect();
    let (rc, text) = match f(&args) {
        Ok(t) => (0, t),
        Err(e) => (1, e.0),
    };
    unsafe { ztcl_set_result(h, text.as_ptr() as *const c_char, text.len()) };
    rc
}

/// The text of a call of `ztcl_result` or `ztcl_error_info`.
fn text_of(r: *const c_char, n: usize) -> String {
    String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(r as *const u8, n) }).into_owned()
}

impl Interp {
    /// Makes an interpreter of Tcl 9.1, with the capability clock, no
    /// compute limit, and a memory limit of 2 GiB.
    pub fn new() -> Result<Interp, Error> {
        let h = unsafe { ztcl_new() };
        if h.is_null() {
            return Err(Error("ztcl: out of memory".into()));
        }
        Ok(Interp {
            h,
            set_output: None,
            set_error_output: None,
            register: Vec::new(),
        })
    }

    /// Sends the text of puts to w. With none, the text is lost.
    pub fn set_output(&mut self, w: Option<Sink>) {
        match w {
            Some(w) => {
                let mut b: Box<Sink> = Box::new(w);
                let ctx = &mut *b as *mut Sink as *mut c_void;
                unsafe { ztcl_set_output(self.h, Some(write_out), ctx) };
                self.set_output = Some(b);
            }
            None => {
                unsafe { ztcl_set_output(self.h, None, std::ptr::null_mut()) };
                self.set_output = None;
            }
        }
    }

    /// Sends the text of puts stderr to w. With none, it goes to the writer
    /// of `set_output`.
    pub fn set_error_output(&mut self, w: Option<Sink>) {
        match w {
            Some(w) => {
                let mut b: Box<Sink> = Box::new(w);
                let ctx = &mut *b as *mut Sink as *mut c_void;
                unsafe { ztcl_set_error_output(self.h, Some(write_out), ctx) };
                self.set_error_output = Some(b);
            }
            None => {
                unsafe { ztcl_set_error_output(self.h, None, std::ptr::null_mut()) };
                self.set_error_output = None;
            }
        }
    }

    /// Sets the Tcl level: "8.6", "9.0", or "9.1".
    pub fn set_tcl_version(&mut self, v: &str) -> Result<(), Error> {
        match unsafe { ztcl_set_tcl_version(self.h, v.as_ptr() as *const c_char, v.len()) } {
            0 => Ok(()),
            1 => Err(Error(format!("ztcl: no Tcl level {v}"))),
            _ => Err(Error("ztcl: out of memory".into())),
        }
    }

    /// Sets the compute units that the scripts can use.
    pub fn set_compute_limit(&mut self, units: u64) {
        unsafe { ztcl_set_compute_limit(self.h, units) }
    }

    /// Gives the compute units that the scripts can still use.
    pub fn compute_left(&mut self) -> u64 {
        unsafe { ztcl_compute_left(self.h) }
    }

    /// Sets the step of the times of clock and time in microseconds: 1, the
    /// default, is the full precision of the host, and 1000 makes clock
    /// clicks and time give multiples of 1 ms, for scripts that are not
    /// trusted.
    pub fn set_clock_precision(&mut self, microseconds: u64) {
        unsafe { ztcl_set_clock_precision(self.h, microseconds) }
    }

    /// Sets the most wall time that one vwait, update, or after, one read
    /// or write of a pipe or a socket, one lookup of a name, one connect,
    /// or one TLS handshake can wait, or 0 for no limit, the default. It
    /// holds for each child interpreter too. A wait past it ends with a Tcl
    /// error, with the error code TCL LIMIT WAIT, so the host gets its
    /// thread back.
    pub fn set_wait_limit(&mut self, microseconds: u64) {
        unsafe { ztcl_set_wait_limit(self.h, microseconds) }
    }

    /// Gives each child that interp create makes after the call a heap of
    /// its own when own is true, and its children get the flag too. The
    /// memory count of such a child, and its limit of interp limit memory,
    /// then depend only on its own scripts: the garbage of the parent does
    /// not move them. Values pass between the heaps as copies. interp share
    /// and interp transfer pass a channel between two heaps. The default,
    /// false, puts each child on the heap of its parent, where interp limit
    /// memory counts pages that the collector of the parent keeps, and the
    /// step at which a child stops can change with the garbage of the
    /// parent.
    pub fn set_child_heap(&mut self, own: bool) {
        unsafe { ztcl_set_child_heap(self.h, own as c_int) }
    }

    /// Sets the memory limit in bytes.
    pub fn set_mem_limit(&mut self, bytes: usize) {
        unsafe { ztcl_set_mem_limit(self.h, bytes) }
    }

    /// Turns on the file commands and the file channels in the folder dir,
    /// the root folder of the scripts. A build with no file layer cannot
    /// open it.
    pub fn set_root(&mut self, dir: &str) -> Result<(), Error> {
        match unsafe { ztcl_set_root(self.h, dir.as_ptr() as *const c_char, dir.len()) } {
            0 => Ok(()),
            1 => Err(Error(format!("ztcl: cannot open the folder {dir}"))),
            _ => Err(Error("ztcl: out of memory".into())),
        }
    }

    /// Turns on the capabilities of a list of names with commas, such as
    /// "event,package", as the flag --allow of the ztcl program does. clock
    /// is on by default, with the clock and the zones of the system (`deny`
    /// turns it off). event gets the clock of the host, and channels makes
    /// stdin, stdout, and stderr channels on the descriptors 0, 1, and 2 of
    /// the process. file and channels give the files of the host when there
    /// is no root of `set_root`. exec and env get a copy of the environment
    /// of the process. A capability gives a script that power of the host:
    /// exec gives it the power of the user. A build with no file layer
    /// knows no name of the host.
    pub fn allow(&mut self, names: &str) -> Result<(), Error> {
        match unsafe { ztcl_allow(self.h, names.as_ptr() as *const c_char, names.len()) } {
            0 => Ok(()),
            1 => Err(Error(format!("ztcl: unknown capability in {names}"))),
            _ => Err(Error("ztcl: out of memory".into())),
        }
    }

    /// Turns off the capabilities of a list of names with commas, as the
    /// flag --deny of the ztcl program does. clock is on in a new
    /// interpreter: deny "clock" before the first script makes the output
    /// of a script depend only on the script and its inputs.
    pub fn deny(&mut self, names: &str) -> Result<(), Error> {
        match unsafe { ztcl_deny(self.h, names.as_ptr() as *const c_char, names.len()) } {
            0 => Ok(()),
            1 => Err(Error(format!("ztcl: unknown capability in {names}"))),
            _ => Err(Error("ztcl: out of memory".into())),
        }
    }

    /// Runs script and gives its result, or the message of its error.
    pub fn eval(&mut self, script: &str) -> Result<String, Error> {
        let rc = unsafe { ztcl_eval(self.h, script.as_ptr() as *const c_char, script.len()) };
        let text = self.result();
        if rc != 0 {
            Err(Error(text))
        } else {
            Ok(text)
        }
    }

    /// Gives the trace of the last error, the value of errorInfo.
    pub fn error_info(&mut self) -> String {
        let mut n = 0usize;
        let r = unsafe { ztcl_error_info(self.h, &mut n) };
        text_of(r, n)
    }

    /// Sets the variable name to value. A name can have a namespace, or an
    /// element of an array, as a(k).
    pub fn set_var(&mut self, name: &str, value: &str) -> Result<(), Error> {
        match unsafe { ztcl_set_var(self.h, name.as_ptr() as *const c_char, name.len(), value.as_ptr() as *const c_char, value.len()) } {
            0 => Ok(()),
            1 => Err(Error(self.result())),
            _ => Err(Error("ztcl: out of memory".into())),
        }
    }

    /// Gives the value of the variable name, or an error when it does not
    /// exist.
    pub fn get_var(&mut self, name: &str) -> Result<String, Error> {
        let rc = unsafe { ztcl_get_var(self.h, name.as_ptr() as *const c_char, name.len()) };
        let text = self.result();
        if rc != 0 {
            Err(Error(text))
        } else {
            Ok(text)
        }
    }

    /// Makes the command name, which calls f with the words of each call,
    /// the name of the command first. f gives the result of the command, or
    /// an error with its message. f can call `eval`. A command of the same
    /// name goes.
    pub fn register(&mut self, name: &str, f: Command) -> Result<(), Error> {
        let mut b: Box<Command> = Box::new(f);
        let ctx = &mut *b as *mut Command as *mut c_void;
        match unsafe { ztcl_register(self.h, name.as_ptr() as *const c_char, name.len(), Some(run_command), ctx) } {
            0 => {
                self.register.push(b);
                Ok(())
            }
            _ => Err(Error("ztcl: out of memory".into())),
        }
    }

    /// The text of the last call: a value or the message of an error.
    fn result(&mut self) -> String {
        let mut n = 0usize;
        let r = unsafe { ztcl_result(self.h, &mut n) };
        text_of(r, n)
    }
}

impl Drop for Interp {
    /// Frees the interpreter.
    fn drop(&mut self) {
        unsafe { ztcl_delete(self.h) };
    }
}

/// Tells whether the build has the JIT. An iOS build has none.
pub fn has_jit() -> bool {
    unsafe { ztcl_has_jit() != 0 }
}

/// Turns on guard pages for the memories of WebAssembly in the process, and
/// gives whether the system has them (Linux on x86-64 and arm64, and arm64
/// macOS). The JIT code then has no bounds checks, and a handler of SIGSEGV
/// and SIGBUS makes an access past the end of a memory a trap. It sends
/// each other fault to the handler that was there before. They are off by
/// default, so the library installs no signal handler unless the embedder
/// calls this. Call it before the first module. A signal handler that the
/// embedder installs after this call must send the faults that it does not
/// handle to the handler before it.
pub fn wasm_guard_pages() -> bool {
    unsafe { ztcl_wasm_guard_pages() != 0 }
}

/// Gives the version of ztcl.
pub fn version() -> String {
    unsafe { CStr::from_ptr(ztcl_version()) }
        .to_string_lossy()
        .into_owned()
}
