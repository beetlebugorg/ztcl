// SPDX-License-Identifier: BSD-2-Clause
//! The Rust binding of the C API of ztcl (include/ztcl.h).
//! An interpreter of Tcl with no capability: no command reaches the files,
//! the network, the processes, the clock, or the environment of the host,
//! and puts goes to the writer of `set_output`. `set_root` turns on the
//! files of one folder, and `allow` turns on other capabilities. A handle
//! is for one thread at a time.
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

extern "C" {
    fn ztcl_new() -> *mut Raw;
    fn ztcl_delete(h: *mut Raw);
    fn ztcl_set_output(h: *mut Raw, f: Option<OutputFn>, ctx: *mut c_void);
    fn ztcl_set_error_output(h: *mut Raw, f: Option<OutputFn>, ctx: *mut c_void);
    fn ztcl_set_tcl_version(h: *mut Raw, v: *const c_char, len: usize) -> c_int;
    fn ztcl_set_compute_limit(h: *mut Raw, units: u64);
    fn ztcl_compute_left(h: *mut Raw) -> u64;
    fn ztcl_set_mem_limit(h: *mut Raw, bytes: usize);
    fn ztcl_set_root(h: *mut Raw, dir: *const c_char, len: usize) -> c_int;
    fn ztcl_allow(h: *mut Raw, names: *const c_char, len: usize) -> c_int;
    fn ztcl_eval(h: *mut Raw, script: *const c_char, len: usize) -> c_int;
    fn ztcl_result(h: *mut Raw, len: *mut usize) -> *const c_char;
    fn ztcl_has_jit() -> c_int;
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

/// One interpreter. It is for one thread at a time.
pub struct Interp {
    h: *mut Raw,
    /// The writer of `set_output`.
    set_output: Option<Box<Sink>>,
    /// The writer of `set_error_output`.
    set_error_output: Option<Box<Sink>>,
}

extern "C" fn write_out(ctx: *mut c_void, bytes: *const c_char, len: usize) {
    let sink = unsafe { &mut *(ctx as *mut Sink) };
    let data = unsafe { std::slice::from_raw_parts(bytes as *const u8, len) };
    let _ = sink.write_all(data);
}

impl Interp {
    /// Makes an interpreter of Tcl 9.1, with no capability, no compute
    /// limit, and a memory limit of 2 GiB.
    pub fn new() -> Result<Interp, Error> {
        let h = unsafe { ztcl_new() };
        if h.is_null() {
            return Err(Error("ztcl: out of memory".into()));
        }
        Ok(Interp {
            h,
            set_output: None,
            set_error_output: None,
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
    /// and event get the clock of the host, in UTC, and channels makes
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

    /// Runs script and gives its result, or the message of its error.
    pub fn eval(&mut self, script: &str) -> Result<String, Error> {
        let rc = unsafe { ztcl_eval(self.h, script.as_ptr() as *const c_char, script.len()) };
        let mut n = 0usize;
        let r = unsafe { ztcl_result(self.h, &mut n) };
        let text =
            String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(r as *const u8, n) })
                .into_owned();
        if rc != 0 {
            Err(Error(text))
        } else {
            Ok(text)
        }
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

/// Gives the version of ztcl.
pub fn version() -> String {
    unsafe { CStr::from_ptr(ztcl_version()) }
        .to_string_lossy()
        .into_owned()
}
