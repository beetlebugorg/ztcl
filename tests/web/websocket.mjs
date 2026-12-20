// Tests web::new and the browser backend of ztcl::websocket (#2538) in
// ztcl-host.wasm with a fake WebSocket: an echo of each message.
//
//   node tests/web/websocket.mjs zig-out/lib/ztcl-host.wasm
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import { compile, Interp } from "../../web/ztcl.mjs";
import * as web from "../../web/ztcl-web.mjs";

const [hostPath] = process.argv.slice(2);
let failed = 0;
const check = (ok, what) => {
  if (!ok) {
    console.error(`FAIL ${what}`);
    failed++;
  }
};
const host = await compile(hostPath);

class MessageEvent extends Event {
  constructor(type, init) {
    super(type);
    this.data = init.data;
  }
}
class CloseEvent extends Event {
  constructor(type, init) {
    super(type);
    this.code = init.code;
    this.reason = init.reason;
    this.wasClean = true;
  }
}
// A WebSocket that opens at the next turn and sends back each message.
const made = [];
class WebSocket extends EventTarget {
  constructor(url, protocols = []) {
    super();
    this.url = url;
    this.protocols = protocols;
    this.readyState = 0;
    this.binaryType = "blob";
    this.sent = [];
    made.push(this);
    setTimeout(() => {
      this.readyState = 1;
      this.dispatchEvent(new Event("open"));
    }, 1);
  }
  send(data) {
    if (this.readyState !== 1) throw new Error("InvalidStateError");
    this.sent.push(data);
    const copy = typeof data === "string" ? data : new Uint8Array(data.buffer ? data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) : data).buffer;
    setTimeout(() => this.dispatchEvent(new MessageEvent("message", { data: copy })), 1);
  }
  close(code, reason) {
    this.readyState = 3;
    this.closed = [code, reason];
    setTimeout(() => this.dispatchEvent(new CloseEvent("close", { code, reason })), 1);
  }
}
const webRoot = { WebSocket, navigator: {} };
const runs = [];
const tick = () => new Promise((res) => setTimeout(res, 5));
const until = async (cond, ms = 10000) => {
  const end = Date.now() + ms;
  while (!cond() && Date.now() < end) await tick();
};

// web::new needs the group of the interface.
let t = await Interp.create(host, { allow: ["web:serial"], web, webRoot });
let r = t.eval("web::new WebSocket ws://127.0.0.1:1/");
check(!r.ok && r.result === 'web: the group "websocket" is not allowed', `web::new of an ungranted group (got ${r.result})`);
t.close();

t = await Interp.create(host, { allow: ["web:websocket"], web, webRoot, onEvents: (x) => runs.push(x) });
const ev = (s) => t.eval(s);
r = ev("web::new Navigator");
check(!r.ok && /no constructor|not allowed|no interface/.test(r.result), `web::new of an interface with no constructor (got ${r.result})`);
r = ev("web::new WebSocket");
check(!r.ok && /wrong # args: should be "web::new WebSocket url \?protocols\?"/.test(r.result), `web::new with too few args (got ${r.result})`);
r = ev("set w [web::new WebSocket ws://127.0.0.1:1/x {chat v2}]");
check(r.ok && /^web\d+$/.test(r.result), `web::new gives a handle (got ${r.result})`);
check(made.length === 1 && made[0].url === "ws://127.0.0.1:1/x" && made[0].protocols.join(",") === "chat,v2", "web::new passes the arguments");
r = ev("web::get $w readyState");
check(r.ok && r.result === "0", `the attributes of the new object (got ${r.result})`);
await until(() => made[0].readyState === 1);
// -bytes: a union of text and bytes takes the bytes.
ev("web::call $w send abc; web::call -bytes $w send [binary format c3 {1 2 255}]");
check(typeof made[0].sent[0] === "string" && made[0].sent[0] === "abc", "web::call sends text");
check(made[0].sent[1] instanceof Uint8Array && Array.from(made[0].sent[1]).join(",") === "1,2,255", "web::call -bytes sends bytes");
ev("web::release $w");

// The package: connect, send before and after the open, -onmessage with
// text and binary, state, and close.
r = ev(`set got {}
proc on {tok type data} {lappend ::got $type $data}
set tok [ztcl::websocket connect ws://127.0.0.1:2/echo -onmessage on]
ztcl::websocket send $tok "héllo"
lindex [ztcl::websocket state $tok] 0`);
check(r.ok && r.result === "connecting", `connect gives a connecting token (got ${r.result})`);
const ws = made[1];
check(ws.binaryType === "arraybuffer", `binaryType is arraybuffer (got ${ws.binaryType})`);
await until(() => ev("set got").result !== "");
r = ev("set got");
check(r.ok && r.result === "text héllo", `a text message sent before the open (got ${r.result})`);
check(ev("lindex [ztcl::websocket state $tok] 0").result === "open", "the state is open");
ev("set got {}; ztcl::websocket send $tok binary [binary format c4 {0 1 128 255}]");
await until(() => ev("set got").result !== "");
r = ev("binary scan [lindex $got 1] c* b; list [lindex $got 0] $b");
check(r.ok && r.result === "binary {0 1 -128 -1}", `a binary message (got ${r.result})`);
r = ev("ztcl::websocket recv $tok");
check(!r.ok && /has -onmessage/.test(r.result), `recv with -onmessage (got ${r.result})`);
r = ev("ztcl::websocket close $tok 1001");
check(!r.ok && /bad close code "1001": the browser takes 1000 or 3000 to 4999/.test(r.result), `a close code the browser rejects (got ${r.result})`);
r = ev("ztcl::websocket close $tok 1000 bye; info exists $tok");
check(r.ok && r.result === "0", `close frees the token (got ${r.result})`);
check(ws.closed?.[0] === 1000 && ws.closed?.[1] === "bye", "close passes the code and the reason");

// A connection with no -onmessage: recv gives the queue, and an empty
// queue is the error of the mode. The close event gives its code.
r = ev("set tok [ztcl::websocket connect ws://127.0.0.1:3/]; ztcl::websocket send $tok one");
await until(() => made[2]?.readyState === 1);
await until(() => ev("llength [set ${tok}(queue)]").result === "1");
r = ev("ztcl::websocket recv $tok");
check(r.ok && r.result === "text one", `recv takes the queue (got ${r.result})`);
r = ev("ztcl::websocket recv $tok");
check(!r.ok && /recv cannot wait in the browser: take the messages with -onmessage/.test(r.result), `recv with an empty queue (got ${r.result})`);
made[2].close(4001, "server gone");
await until(() => ev("lindex [ztcl::websocket state $tok] 0").result === "closed");
r = ev("ztcl::websocket state $tok");
check(r.ok && r.result === "closed 4001 {server gone}", `the close event (got ${r.result})`);
r = ev("ztcl::websocket recv $tok");
check(r.ok && r.result === "close {4001 {server gone}}", `the close in the queue (got ${r.result})`);
r = ev("ztcl::websocket send $tok x");
check(!r.ok && /the connection is closed/.test(r.result), `send after the close (got ${r.result})`);

// -maxmessage: a message over the limit closes the connection with 1009
// in the state, and the handle of the WebSocket is released.
r = ev(`set t2 [ztcl::websocket connect ws://127.0.0.1:5/ -maxmessage 4]
ztcl::websocket send $t2 "héllo"
ztcl::websocket send $t2 ok`);
await until(() => ev("lindex [ztcl::websocket state $t2] 0").result === "closed");
r = ev("ztcl::websocket state $t2");
check(r.ok && r.result === "closed 1009 {message too big}", `a message over -maxmessage (got ${r.result})`);
r = ev("ztcl::websocket recv $t2");
check(r.ok && r.result === "close {1009 {message too big}}", `the close of a long message in the queue (got ${r.result})`);
check(made[3].closed?.[0] === 4009, "the browser gets the close code 4009");
r = ev("ztcl::websocket close $t2; info exists $t2");
check(r.ok && r.result === "0", `close after the limit frees the token (got ${r.result})`);
// The text counts in bytes of UTF-8: 4 bytes pass, "héllo" has 6.
r = ev(`set got {}
proc on {tok type data} {lappend ::got $type $data}
set t2 [ztcl::websocket connect ws://127.0.0.1:6/ -maxmessage 6 -onmessage on]
ztcl::websocket send $t2 "héllo"`);
await until(() => ev("set got").result !== "");
r = ev("set got");
check(r.ok && r.result === "text héllo", `a message at the limit passes (got ${r.result})`);
ev("ztcl::websocket close $t2");

// A close event from the server releases the handle of the WebSocket
// and its listeners; the token stays for state and recv until close.
ev("set t2 [ztcl::websocket connect ws://127.0.0.1:7/]");
await until(() => made[5]?.readyState === 1);
made[5].close(1001, "going");
await until(() => ev("lindex [ztcl::websocket state $t2] 0").result === "closed");
r = ev("set ${t2}(web)");
check(r.ok && r.result === "", `the handle of the WebSocket is released at the close event (got ${r.result})`);
r = ev("ztcl::websocket recv $t2");
check(r.ok && r.result === "close {1001 going}", `recv after the release (got ${r.result})`);
r = ev("ztcl::websocket close $t2; info exists $t2");
check(r.ok && r.result === "0", `close after a close event frees the token (got ${r.result})`);

// The commands that the browser does not have.
r = ev("ztcl::websocket server 0 {}");
check(!r.ok && /a page cannot listen/.test(r.result), `server (got ${r.result})`);
r = ev("ztcl::websocket connect ws://127.0.0.1:4/ -headers {Origin x}");
check(!r.ok && /the browser sets the headers/.test(r.result), `-headers (got ${r.result})`);
r = ev("ztcl::websocket ping $tok");
check(!r.ok && /the browser sends the pings/.test(r.result), `ping (got ${r.result})`);
check(runs.every((x) => x.ok), `each run of the events is ok (got ${JSON.stringify(runs.filter((x) => !x.ok))})`);
t.close();

if (failed) {
  console.error(`${failed} failed`);
  process.exit(1);
}
console.log("websocket ok");
