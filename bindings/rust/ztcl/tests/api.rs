// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// The tests of the Rust binding. Build the library with `zig build embed`,
// then run, from the root of the tree:
// ZTCL_LIB_DIR=$PWD/zig-out/lib cargo test --manifest-path bindings/rust/ztcl/Cargo.toml

use std::cell::Cell;
use std::rc::Rc;
use ztcl::{Error, Interp};

#[test]
fn eval_and_error_info() {
    let mut it = Interp::new().unwrap();
    assert_eq!(it.eval("expr {6 * 7}").unwrap(), "42");
    assert_eq!(it.eval("error boom"), Err(Error("boom".into())));
    assert!(it.error_info().contains("\"error boom\""));
}

#[test]
fn vars() {
    let mut it = Interp::new().unwrap();
    it.set_var("a(k)", "hello world").unwrap();
    assert_eq!(it.eval("set a(k)").unwrap(), "hello world");
    assert_eq!(it.get_var("a(k)").unwrap(), "hello world");
    assert!(it.get_var("nope").unwrap_err().0.contains("no such variable"));
    assert!(it.set_var("a", "x").unwrap_err().0.contains("variable is array"));
}

#[test]
fn register() {
    let mut it = Interp::new().unwrap();
    let calls = Rc::new(Cell::new(0));
    let seen = calls.clone();
    it.register(
        "host::join",
        Box::new(move |args: &[String]| {
            seen.set(seen.get() + 1);
            if args.len() < 2 {
                return Err(Error("wrong # args".into()));
            }
            Ok(args[1..].join("+"))
        }),
    )
    .unwrap();
    assert_eq!(it.eval("host::join a {b c} d").unwrap(), "a+b c+d");
    assert_eq!(it.eval("catch {host::join} m; set m").unwrap(), "wrong # args");
    assert_eq!(it.eval("rename host::join j; j x y").unwrap(), "x+y");
    assert_eq!(calls.get(), 3);
}

#[test]
fn compute_limit() {
    let mut it = Interp::new().unwrap();
    it.set_compute_limit(10000);
    assert!(it.eval("while 1 {}").is_err());
    assert_eq!(it.compute_left(), 0);
}

#[test]
fn deny_clock() {
    let mut it = Interp::new().unwrap();
    assert_eq!(it.eval("expr {[clock seconds] > 1700000000}").unwrap(), "1");
    it.deny("clock").unwrap();
    assert_eq!(it.eval("info commands clock").unwrap(), "");
}
