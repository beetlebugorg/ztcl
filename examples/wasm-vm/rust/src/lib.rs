//! A WebAssembly module in Rust that starts a Linux guest through the
//! import family `vm` of ztcl::wasm::host (wit/host/vm.wit), runs a command in
//! it, prints the output, and deletes the guest.
//!
//! Build: cargo build --release --target wasm32-unknown-unknown
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

mod vm {
    #[link(wasm_import_module = "vm")]
    extern "C" {
        fn last_error(buf: *mut u8, cap: i32) -> i32;
        fn create(opts: *const u8, len: i32) -> i32;
        fn start(g: i32) -> i32;
        fn exec(g: i32, argv: *const u8, argv_len: i32, stdin: *const u8, stdin_len: i32, timeout_ms: i32) -> i32;
        fn exit_code(g: i32) -> i32;
        fn output(g: i32, stream: i32, buf: *mut u8, cap: i32) -> i32;
        fn delete(g: i32) -> i32;
    }

    /// An error of the family: the code and the text of `last_error`.
    pub struct Error {
        pub code: i32,
        pub text: String,
    }

    /// Gives the value of a call, or its error.
    fn check(r: i32) -> Result<i32, Error> {
        if r >= 0 {
            return Ok(r);
        }
        Err(Error { code: r, text: String::from_utf8_lossy(&bytes(|p, c| unsafe { last_error(p, c) })).into_owned() })
    }

    /// Calls f with a buffer, and again with a larger one when the result
    /// is longer than the buffer.
    fn bytes(f: impl Fn(*mut u8, i32) -> i32) -> Vec<u8> {
        let mut buf = vec![0u8; 256];
        loop {
            let n = f(buf.as_mut_ptr(), buf.len() as i32);
            if n < 0 {
                return Vec::new();
            }
            if n as usize <= buf.len() {
                buf.truncate(n as usize);
                return buf;
            }
            buf.resize(n as usize, 0);
        }
    }

    /// A list of words: for each, its length as a 32-bit little-endian
    /// number, then its bytes.
    fn words(items: &[&str]) -> Vec<u8> {
        let mut out = Vec::new();
        for w in items {
            out.extend_from_slice(&(w.len() as u32).to_le_bytes());
            out.extend_from_slice(w.as_bytes());
        }
        out
    }

    /// The result of `exec`.
    pub struct Output {
        pub exit: i32,
        pub stdout: Vec<u8>,
        pub stderr: Vec<u8>,
    }

    /// A guest. Its drop deletes it.
    pub struct Guest(i32);

    impl Guest {
        pub fn create(options: &[&str]) -> Result<Guest, Error> {
            let w = words(options);
            check(unsafe { create(w.as_ptr(), w.len() as i32) }).map(Guest)
        }

        pub fn start(&self) -> Result<(), Error> {
            check(unsafe { start(self.0) }).map(|_| ())
        }

        pub fn exec(&self, argv: &[&str], stdin: &[u8], timeout_ms: i32) -> Result<Output, Error> {
            let w = words(argv);
            check(unsafe { exec(self.0, w.as_ptr(), w.len() as i32, stdin.as_ptr(), stdin.len() as i32, timeout_ms) })?;
            Ok(Output {
                exit: check(unsafe { exit_code(self.0) })?,
                stdout: bytes(|p, c| unsafe { output(self.0, 1, p, c) }),
                stderr: bytes(|p, c| unsafe { output(self.0, 2, p, c) }),
            })
        }
    }

    impl Drop for Guest {
        fn drop(&mut self) {
            unsafe { delete(self.0) };
        }
    }
}

#[link(wasm_import_module = "env")]
extern "C" {
    fn print(ptr: *const u8, len: i32);
}

fn say(text: &str) {
    unsafe { print(text.as_ptr(), text.len() as i32) }
}

fn main() -> Result<(), vm::Error> {
    let guest = vm::Guest::create(&["-memory", "64"])?;
    guest.start()?;
    let out = guest.exec(&["/bin/busybox", "sh", "-c", "/bin/busybox uname -sm; /bin/busybox tr a-z A-Z"], b"hello from rust\n", 0)?;
    say(&format!("exit {}\n", out.exit));
    say(&String::from_utf8_lossy(&out.stdout));
    say(&String::from_utf8_lossy(&out.stderr));
    Ok(())
}

/// The entry point of the host. Gives 0, or 1 after an error.
#[no_mangle]
pub extern "C" fn run() -> i32 {
    match main() {
        Ok(()) => 0,
        Err(e) => {
            say(&format!("error {}: {}\n", e.code, e.text));
            1
        }
    }
}
