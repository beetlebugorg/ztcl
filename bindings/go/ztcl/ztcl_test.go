// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

// The tests of the Go binding. Build the library with `zig build embed`,
// then run, from the root of the tree:
// CGO_CFLAGS="-I$PWD/zig-out/include" CGO_LDFLAGS="-L$PWD/zig-out/lib" go -C bindings/go test ./ztcl

package ztcl

import (
	"errors"
	"strings"
	"testing"
)

func newInterp(t *testing.T) *Interp {
	t.Helper()
	in, err := New()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(in.Close)
	return in
}

func TestEval(t *testing.T) {
	in := newInterp(t)
	if r, err := in.Eval("expr {6 * 7}"); err != nil || r != "42" {
		t.Fatalf("got %q, %v", r, err)
	}
	_, err := in.Eval("error boom")
	var te *Error
	if !errors.As(err, &te) || te.Message != "boom" {
		t.Fatalf("got %v", err)
	}
	if info := in.ErrorInfo(); !strings.Contains(info, `"error boom"`) {
		t.Fatalf("errorInfo %q", info)
	}
}

func TestVars(t *testing.T) {
	in := newInterp(t)
	if err := in.SetVar("a(k)", "hello world"); err != nil {
		t.Fatal(err)
	}
	if r, err := in.Eval("set a(k)"); err != nil || r != "hello world" {
		t.Fatalf("got %q, %v", r, err)
	}
	if r, err := in.GetVar("a(k)"); err != nil || r != "hello world" {
		t.Fatalf("got %q, %v", r, err)
	}
	if _, err := in.GetVar("nope"); err == nil || !strings.Contains(err.Error(), "no such variable") {
		t.Fatalf("got %v", err)
	}
	if err := in.SetVar("a", "x"); err == nil || !strings.Contains(err.Error(), "variable is array") {
		t.Fatalf("got %v", err)
	}
}

func TestRegister(t *testing.T) {
	in := newInterp(t)
	calls := 0
	err := in.Register("host::join", func(args []string) (string, error) {
		calls++
		if len(args) < 2 {
			return "", errors.New("wrong # args")
		}
		// A command can run a script in the interpreter.
		n, err := in.Eval("llength {" + strings.Join(args[1:], " ") + "}")
		if err != nil {
			return "", err
		}
		return strings.Join(args[1:], "+") + "=" + n, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if r, err := in.Eval("host::join a {b c} d"); err != nil || r != "a+b c+d=4" {
		t.Fatalf("got %q, %v", r, err)
	}
	if r, err := in.Eval("catch {host::join} m; set m"); err != nil || r != "wrong # args" {
		t.Fatalf("got %q, %v", r, err)
	}
	if r, err := in.Eval("rename host::join j; j x y"); err != nil || r != "x+y=2" {
		t.Fatalf("got %q, %v", r, err)
	}
	if calls != 3 {
		t.Fatalf("calls %d", calls)
	}
}

func TestComputeLimit(t *testing.T) {
	in := newInterp(t)
	in.SetComputeLimit(10000)
	if _, err := in.Eval("while 1 {}"); err == nil {
		t.Fatal("no error at the compute limit")
	}
	if left := in.ComputeLeft(); left != 0 {
		t.Fatalf("left %d", left)
	}
}

func TestDenyClock(t *testing.T) {
	in := newInterp(t)
	if r, err := in.Eval("expr {[clock seconds] > 1700000000}"); err != nil || r != "1" {
		t.Fatalf("clock is on by default: got %q, %v", r, err)
	}
	if err := in.Deny("clock"); err != nil {
		t.Fatal(err)
	}
	if r, err := in.Eval("info commands clock"); err != nil || r != "" {
		t.Fatalf("got %q, %v", r, err)
	}
}
