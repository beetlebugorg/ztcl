// A small ES module over the C ABI of ztcl.wasm. It runs in a browser,
// in a Web Worker, and in Node.js.
//
// Each Interp has its own WebAssembly instance. The linear memory of an
// instance never shrinks, so close() and a new Interp give the memory
// back to the host. ztcl.wasm has no imports. The text of `puts` goes
// into a buffer, and eval() passes it to `onOutput` when the script ends.
//
// The default module is the ztcl.wasm file next to this file. Bundlers
// (Vite, webpack 5, esbuild, Rollup) find it through the
// `new URL("./ztcl.wasm", import.meta.url)` form, and a CDN serves it
// from the folder of this file.
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

const encoder = new TextEncoder();
const decoder = new TextDecoder();

// The compute limit of the C ABI is a u64. This value is "no limit".
const NO_LIMIT = 0xffffffffffffffffn;

/// The URL of the ztcl.wasm file next to this file.
export function wasmURL() {
  return new URL("./ztcl.wasm", import.meta.url);
}

// The built-in modules of Node.js, through process.getBuiltinModule
// (Node.js 22.3 and later). The file has no `node:` import, so a
// bundler for the browser needs no shim.
function nodeModule(name) {
  return globalThis.process?.getBuiltinModule?.(name);
}

// True when `x` is an options object and not a source.
function isOptions(x) {
  return x != null && Object.getPrototypeOf(x) === Object.prototype;
}

/// Compiles ztcl.wasm. `source` is a URL, a Response, bytes, or a
/// WebAssembly.Module. With no source, it is the ztcl.wasm file next
/// to this file.
export async function compile(source = wasmURL()) {
  if (source instanceof WebAssembly.Module) return source;
  if (typeof source === "string" || source instanceof URL) {
    // In Node.js, a string with no scheme is a file path.
    const fs = nodeModule("node:fs/promises");
    const path = typeof source === "string" && fs && !globalThis.location && !/^[a-z][a-z0-9+.-]*:/i.test(source);
    const url = path ? nodeModule("node:url").pathToFileURL(source) : new URL(source, globalThis.location?.href);
    if (url.protocol === "file:" && fs) {
      return WebAssembly.compile(await fs.readFile(url));
    }
    source = await fetch(url);
  }
  if (typeof Response !== "undefined" && source instanceof Response) {
    if (!source.ok) throw new Error(`ztcl.wasm: HTTP ${source.status}`);
    if (WebAssembly.compileStreaming && source.headers.get("content-type") === "application/wasm") {
      return WebAssembly.compileStreaming(source);
    }
    source = await source.arrayBuffer();
  }
  return WebAssembly.compile(source);
}

// The orders of the columns of ztcl_point_run (`point.Field` and `point.Out`).
const POINT_FIELDS = ["x", "y", "z", "width", "height", "speed", "flow", "feature", "layer", "path", "dist"];
const POINT_OUTS = ["offset", "move_x", "move_y", "width", "flow", "speed", "skip"];

// The modifier keys of an event, for `%mods` of `dom on`.
function mods(ev) {
  return [["alt", ev.altKey], ["ctrl", ev.ctrlKey], ["meta", ev.metaKey], ["shift", ev.shiftKey]].filter((m) => m[1]).map((m) => m[0]);
}

// Gives true for an element that takes text: a text input, a textarea,
// a select, or an element with contenteditable.
function isField(t) {
  if (!t || t.nodeType !== 1) return false;
  if (t.isContentEditable) return true;
  const tag = String(t.tagName ?? "").toUpperCase();
  if (tag === "TEXTAREA" || tag === "SELECT") return true;
  return tag === "INPUT" && !/^(button|checkbox|color|file|hidden|image|radio|range|reset|submit)$/i.test(String(t.type ?? "text"));
}

// A key of `dom on -prevent`, such as `Enter`, `k`, or `Ctrl+k`. The
// names of the modifiers are Alt, Ctrl, Meta, and Shift, in any case.
function parseKey(spec) {
  const parts = spec.split("+");
  const key = parts.pop() || "+";
  const set = new Set(parts.map((p) => p.toLowerCase()));
  return { key, alt: set.has("alt"), ctrl: set.has("ctrl"), meta: set.has("meta"), shift: set.has("shift") };
}

// Gives true when the event is the key: the same key (a letter in any
// case), and the same Alt, Ctrl, and Meta. Shift must be down when the
// key names it; else Shift does not count, so `?` matches on each
// keyboard.
function keyMatch(k, ev) {
  const name = String(ev.key ?? "");
  const same = k.key.length === 1 ? name.toLowerCase() === k.key.toLowerCase() : name === k.key;
  return same && !!ev.altKey === k.alt && !!ev.ctrlKey === k.ctrl && !!ev.metaKey === k.meta && (!k.shift || !!ev.shiftKey);
}

/// The error of `Interp.call` and of the `tcl` proxy: `message` is the
/// error message, `code` the value of `-errorcode`, and `info` the
/// value of `-errorinfo` (ztcl#1516).
export class TclError extends Error {
  constructor(message, code = "NONE", info = "") {
    super(message);
    this.name = "TclError";
    this.code = code;
    this.info = info;
  }
}

/// The text of one argument of `call`: a string as it is, a number, a
/// bigint, or a boolean as its text, and an array as a Tcl list of the
/// texts of its items.
export function wordText(v) {
  if (typeof v === "string") return v;
  if (typeof v === "number" || typeof v === "bigint" || typeof v === "boolean") return String(v);
  if (Array.isArray(v)) return tclList(v.map(wordText));
  throw new TypeError(`call: an argument must be a string, a number, a boolean, or an array, not ${v === null ? "null" : typeof v}`);
}

// One item of a Tcl list: bare when it has no special character, in
// braces when its braces balance and it has no backslash, and else with
// a backslash before each special character.
function listItem(s, first) {
  if (s === "") return "{}";
  if (/^[^\s{}\[\]$"\\;]+$/.test(s) && !(first && s[0] === "#")) return s;
  let depth = 0;
  let balanced = !s.includes("\\");
  for (const c of s) {
    if (c === "{") depth++;
    else if (c === "}" && --depth < 0) balanced = false;
  }
  if (balanced && depth === 0) return `{${s}}`;
  const named = { "\n": "\\n", "\t": "\\t", "\r": "\\r", "\v": "\\v", "\f": "\\f" };
  return s.replace(/[\s{}\[\]$"\\;#]/g, (c) => named[c] ?? "\\" + c);
}

/// A Tcl list of the strings `items`, which Tcl reads back as the same
/// items.
export function tclList(items) {
  return items.map((s, i) => listItem(s, i === 0)).join(" ");
}

// A proxy of the commands of an interpreter: `p.NAME(...args)` runs
// `NAME ...args`, and `p.NAME.SUB(...args)` runs `NAME SUB ...args`.
// `run` gets the words. `then` is no property, so a proxy is no
// promise.
function commandProxy(run, prefix = []) {
  const f = (...args) => run([...prefix, ...args]);
  return new Proxy(f, {
    get(_, prop) {
      if (typeof prop !== "string" || prop === "then") return undefined;
      return commandProxy(run, [...prefix, prop]);
    },
    apply(_, __, args) {
      return run([...prefix, ...args]);
    },
  });
}

/// The host of the command `dom` of src/wasmdom.zig: the table of
/// handles, the checks of each call, and the listeners of `dom on` with
/// the queue of their events. Interp makes one for `allow: ["dom"]`. A
/// page that runs another module that links ztcl, such as ztk.wasm,
/// makes one too and gives `call` as the import `ztcl_host.dom`. Options:
/// exports (the exports of the instance: `memory` and the global
/// `ztcl_dom_reply`), alloc (a function that gives memory of the module
/// for n bytes, which the module frees), root (the element of handle 0),
/// html (true for the grant "dom-html"), and kick (a function that the
/// host calls after an event goes into the queue).
export class DomHost {
  constructor({ exports, alloc, root, html = false, kick = () => {} }) {
    this.x = exports;
    this.alloc = alloc;
    this.root = root;
    this.html = html;
    this._kick = kick;
    this._handles = new Map();
    this._ids = new Map();
    this._nextHandle = 1;
    // The elements of `dom create`. A tree of them that is not in the
    // document yet is in scope, so a script can build it before
    // `dom append`.
    this._made = new WeakSet();
    // The scripts of `dom on` by "handle:event", and the events that
    // wait for take().
    this._listeners = new Map();
    this._queue = [];
  }

  /// Gives the events of the queue, { script, vals } each, in the order
  /// of the page, and empties the queue. The page runs each script with
  /// `ztcl_dom_event`, or with the export of its module that calls
  /// `wasmdom.runPacked`, and `vals` joined by zero bytes.
  take() {
    const q = this._queue;
    if (q.length) this._queue = [];
    return q;
  }

  /// Removes each listener of `dom on`.
  close() {
    for (const l of this._listeners.values()) l.el.removeEventListener(l.type, l.fn);
    this._listeners.clear();
    this._queue = [];
  }

  _text(ptr, len) {
    if (!len) return "";
    return decoder.decode(new Uint8Array(this.x.memory.buffer, ptr >>> 0, len));
  }

  /// The import `ztcl_host.dom`. A handle is an index in a table, and 0
  /// is the root. Each element must be the root or below it. The reply
  /// text goes into the memory of the module.
  call(op, h, a, aLen, b, bLen) {
    const root = this.root;
    const reply = (text) => {
      const bytes = encoder.encode(text);
      if (!bytes.length) return;
      const p = this.alloc(bytes.length);
      new Uint8Array(this.x.memory.buffer, p, bytes.length).set(bytes);
      const slot = new Uint32Array(this.x.memory.buffer, this.x.ztcl_dom_reply.value, 2);
      slot[0] = p;
      slot[1] = bytes.length;
    };
    const fail = (msg) => {
      reply(msg);
      return -1;
    };
    // An element is in scope when it is the root or below it, or when
    // the top of its tree is an element of `dom create` that is not in
    // the document.
    const inScope = (e) => {
      if (e === root || root.contains(e)) return true;
      let top = e;
      while (top.parentNode) top = top.parentNode;
      return this._made.has(top) && !top.isConnected;
    };
    let el = root;
    if (h !== 0) {
      el = this._handles.get(h);
      if (!el || !inScope(el)) return fail(`invalid DOM handle "dom${h}"`);
    }
    const handle = (e) => {
      let id = this._ids.get(e);
      if (!id) {
        id = this._nextHandle++;
        this._handles.set(id, e);
        this._ids.set(e, id);
      }
      return id;
    };
    const sa = this._text(a, aLen);
    const sb = this._text(b, bLen);
    // The window of the root, for go, location, and scroll.
    const win = () => root.ownerDocument?.defaultView ?? globalThis;
    // No command runs JavaScript: no element that loads or runs code,
    // no event attribute, and no `javascript:` URL.
    const badTags = ["script", "iframe", "frame", "frameset", "object", "embed", "base", "link", "meta", "template"];
    const badAttr = (n, v) => {
      n = n.toLowerCase();
      if (n.startsWith("on") || n === "srcdoc" || n === "is") return true;
      const url = String(v).replace(/[\s\x00-\x1f]/g, "").toLowerCase();
      return url.startsWith("javascript:") || url.startsWith("vbscript:");
    };
    try {
      switch (op) {
        case 1: {
          const e = el.querySelector(sa);
          return e ? handle(e) : 0;
        }
        case 2:
          reply(Array.from(el.querySelectorAll(sa), (e) => handle(e)).join(" "));
          return 0;
        case 3:
          reply(el.textContent ?? "");
          return 0;
        case 4:
          el.textContent = sa;
          return 0;
        case 5:
          reply(el.getAttribute(sa) ?? "");
          return 0;
        case 6:
          if (badAttr(sa, sb)) return fail(`dom attr: the attribute "${sa}" can run code`);
          el.setAttribute(sa, sb);
          return 0;
        case 7: // class: `sa` is add, remove, toggle, or has.
          if (sa === "add") el.classList.add(sb);
          else if (sa === "remove") el.classList.remove(sb);
          else if (sa === "toggle") return el.classList.toggle(sb) ? 1 : 0;
          else return el.classList.contains(sb) ? 1 : 0;
          return 0;
        case 8:
          reply(el.style.getPropertyValue(sa));
          return 0;
        case 9:
          el.style.setProperty(sa, sb);
          return 0;
        case 10:
          reply(String(el.type === "checkbox" || el.type === "radio" ? (el.checked ? 1 : 0) : (el.value ?? "")));
          return 0;
        case 11:
          if (el.type === "checkbox" || el.type === "radio") el.checked = sa !== "" && sa !== "0";
          else el.value = sa;
          return 0;
        case 12:
          el.focus();
          return 0;
        case 13: {
          const tag = sa.toLowerCase();
          if (!/^[a-z][a-z0-9-]*$/.test(tag) || badTags.includes(tag)) return fail(`dom create: the element "${sa}" is not allowed`);
          const e = (root.ownerDocument ?? document).createElement(tag);
          this._made.add(e);
          return handle(e);
        }
        case 14: {
          // append: `b` is the handle of the child as text.
          const kid = this._handles.get(Number(sb));
          if (!kid || !inScope(kid)) return fail(`invalid DOM handle "dom${sb}"`);
          if (kid === root || kid.contains(el)) return fail("dom append: an element cannot go below itself");
          el.appendChild(kid);
          return 0;
        }
        case 15:
          if (el === root) return fail("dom remove: the root stays");
          // The tree of the element leaves the scope with it.
          el.remove();
          for (const [k, l] of this._listeners) {
            if (l.el !== el) continue;
            el.removeEventListener(l.type, l.fn);
            this._listeners.delete(k);
          }
          this._made.delete(el);
          this._handles.delete(h);
          this._ids.delete(el);
          return 0;
        case 16:
          reply(el.innerHTML);
          return 0;
        case 17:
          if (!this.html) return fail('dom html: setting HTML needs the grant "dom-html"');
          el.innerHTML = sa;
          return 0;
        case 18: {
          // on: `sa` is the event type and `sb` the script.
          if (!/^[a-z][a-z0-9_-]*$/.test(sa)) return fail(`dom on: bad event "${sa}"`);
          const key = `${h}:${sa}`;
          const old = this._listeners.get(key);
          if (old) el.removeEventListener(sa, old.fn);
          const fn = (ev) => {
            // An element that left the scope runs no script.
            if (!inScope(el)) return;
            // The keys of `-prevent`: the script runs later from the
            // queue, so the listener stops the default action now.
            // A key that the reader types in a text field below the
            // element stays in the field.
            const l = this._listeners.get(key);
            const typed = ev.target !== el && isField(ev.target);
            if (l?.prevent && !typed && l.prevent.some((k) => keyMatch(k, ev))) ev.preventDefault?.();
            const t = ev.target;
            const value = t && (t.type === "checkbox" || t.type === "radio") ? (t.checked ? "1" : "0") : String(t?.value ?? "");
            const target = t && t.nodeType === 1 && inScope(t) ? `dom${handle(t)}` : "";
            const num = (n) => (typeof n === "number" ? String(n) : "");
            this._queue.push({ script: sb, vals: [num(ev.clientX), num(ev.clientY), String(ev.key ?? ""), value, target, mods(ev).join(" ")] });
            this._kick();
          };
          el.addEventListener(sa, fn);
          this._listeners.set(key, { el, type: sa, fn });
          return 0;
        }
        case 19: {
          const key = `${h}:${sa}`;
          const old = this._listeners.get(key);
          if (old) el.removeEventListener(sa, old.fn);
          this._listeners.delete(key);
          return 0;
        }
        case 20: {
          // prevent: `sa` is the event type and `sb` the list of keys,
          // each as `Ctrl+Shift+k`. Tcl checked that `sb` is a list.
          const l = this._listeners.get(`${h}:${sa}`);
          if (!l) return fail(`dom on: no script for "${sa}"`);
          l.prevent = sb.split(/\s+/).filter(Boolean).map(parseKey);
          return 0;
        }
        case 21: {
          // go: a URL of the same origin as the page, http or https.
          const loc = win().location;
          if (!loc) return fail("dom go: the page has no location");
          let u;
          try { u = new URL(sa, loc.href); } catch { return fail(`dom go: bad URL "${sa}"`); }
          if (u.origin !== new URL(loc.href).origin || !/^https?:$/.test(u.protocol)) return fail(`dom go: the URL "${sa}" is not of the origin of the page`);
          loc.assign(u.href);
          return 0;
        }
        case 22:
          reply(String(win().location?.href ?? ""));
          return 0;
        case 23:
          el.scrollIntoView?.({ block: "nearest", inline: "nearest" });
          return 0;
        case 24: {
          // scroll by: pixels, or a percent of the size of the window.
          const w = win();
          const px = (v, size) => (v.endsWith("%") ? (Number(v.slice(0, -1)) * size) / 100 : Number(v));
          w.scrollBy?.(px(sa, w.innerWidth ?? 0), px(sb, w.innerHeight ?? 0));
          return 0;
        }
        case 25: {
          const w = win();
          w.scrollTo?.(0, sa === "top" ? 0 : (w.document?.documentElement?.scrollHeight ?? 0));
          return 0;
        }
      }
      return fail(`dom: unknown operation ${op}`);
    } catch (e) {
      return fail(String(e.message || e));
    }
  }
}

/// The code of the AudioWorklet of the microphone. It turns the samples
/// of the AudioContext into mono samples at the rate of `ztcl::audio
/// listen` (a linear resample), and posts a Float32Array each 20 ms.
export const micWorklet = `
class ZtclMic extends AudioWorkletProcessor {
  constructor(o) {
    super();
    const rate = o.processorOptions.rate;
    this.step = sampleRate / rate;
    this.pos = 0;
    this.last = 0;
    this.buf = new Float32Array(Math.max(1, Math.round(rate / 50)));
    this.k = 0;
  }
  process(inputs) {
    const ch = inputs[0] && inputs[0][0];
    if (!ch || !ch.length) return true;
    const n = ch.length;
    for (;;) {
      const i = Math.floor(this.pos);
      if (i + 1 >= n) break;
      const a = i < 0 ? this.last : ch[i];
      this.buf[this.k++] = a + (this.pos - i) * (ch[i + 1] - a);
      if (this.k === this.buf.length) {
        this.port.postMessage(this.buf.slice());
        this.k = 0;
      }
      this.pos += this.step;
    }
    this.pos -= n;
    this.last = ch[n - 1];
    return true;
  }
}
registerProcessor("ztcl-mic", ZtclMic);
`;

// Asks the page for the microphone, and calls onBlock with each block
// of mono samples at `rate` Hz. `media` has navigator, AudioContext,
// AudioWorkletNode, Blob, and URL (globalThis, or fakes in a test).
// Gives a function that stops the input.
// One frame of the screen that the user picks in getDisplayMedia, as the
// bytes of a PNG. `env` gives navigator and document.
async function grabScreen(env) {
  const md = env.navigator?.mediaDevices;
  if (!md?.getDisplayMedia) {
    const e = new Error("this browser has no getDisplayMedia");
    e.name = "NotSupportedError";
    throw e;
  }
  const stream = await md.getDisplayMedia({ video: true, audio: false });
  try {
    const video = env.document.createElement("video");
    video.muted = true;
    video.srcObject = stream;
    await video.play();
    if (video.requestVideoFrameCallback) await new Promise((ok) => video.requestVideoFrameCallback(() => ok()));
    const canvas = env.document.createElement("canvas");
    canvas.width = video.videoWidth;
    canvas.height = video.videoHeight;
    canvas.getContext("2d").drawImage(video, 0, 0);
    const blob = await new Promise((ok, no) => canvas.toBlob((b) => (b ? ok(b) : no(new Error("the canvas gave no PNG"))), "image/png"));
    return new Uint8Array(await blob.arrayBuffer());
  } finally {
    for (const t of stream.getTracks()) t.stop();
  }
}

async function startMic(rate, media, onBlock) {
  const devices = media.navigator?.mediaDevices;
  if (!devices?.getUserMedia || !media.AudioContext) throw new Error("this page has no microphone");
  const stream = await devices.getUserMedia({ audio: { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false } });
  const ctx = new media.AudioContext();
  const url = media.URL.createObjectURL(new media.Blob([micWorklet], { type: "text/javascript" }));
  try {
    await ctx.audioWorklet.addModule(url);
  } finally {
    media.URL.revokeObjectURL(url);
  }
  const src = ctx.createMediaStreamSource(stream);
  const node = new media.AudioWorkletNode(ctx, "ztcl-mic", { numberOfInputs: 1, numberOfOutputs: 1, channelCount: 1, channelCountMode: "explicit", processorOptions: { rate } });
  node.port.onmessage = (e) => onBlock(e.data);
  src.connect(node);
  // The node gives silence; it goes to the output so that the context runs it.
  node.connect(ctx.destination);
  if (ctx.state === "suspended") await ctx.resume?.();
  return () => {
    node.port.onmessage = null;
    src.disconnect();
    node.disconnect();
    for (const t of stream.getTracks()) t.stop();
    ctx.close();
  };
}

// A trap of the module, or the full stack of the browser: in Chromium and
// Safari, and in Firefox. An error of a script does not come as an exception.
const isCrash = (e) => e instanceof WebAssembly.RuntimeError || /call stack size|too much recursion/.test(e?.message ?? "");

export class Interp {
  /// Makes an interpreter in a new instance of `module`. `module` is a
  /// source as for compile(), and it can be left out.
  /// Options: computeLimit (compute units for each eval, null for no limit),
  /// memLimit (bytes), onOutput (a function that gets the `puts` text),
  /// allow (a list of capabilities: "file" for the files of a bundle;
  /// "clock", "event", "mic", "dom", "dom-html", and the groups of the Web
  /// APIs, for example "web:serial", with ztcl-host.wasm), webRoot (the
  /// global object of `web::root`, globalThis by default), web (the
  /// module web/ztcl-web.mjs, which a page imports for a group of `web:`),
  /// media (the object with navigator, AudioContext, AudioWorkletNode,
  /// Blob, and URL for "mic", globalThis by default),
  /// webComputeLimit (the compute units of each script of a result or
  /// an event of `web::`),
  /// onEvents (a function that gets the result of each run of the
  /// events of a timer), point (true adds `point proc` and the output commands), and
  /// packages (a function of a file name for the `load` command of the C
  /// packages, in a build with `-Dcext-wasm`: see _addLoad), and tcl
  /// (the Tcl release that the commands follow: "8.6", the default, or
  /// "9.1").
  static async create(module, options = {}) {
    if (isOptions(module)) [module, options] = [undefined, module];
    const mod = await compile(module);
    // `ztcl-host.wasm` imports the module `ztcl_host`. Its calls go to
    // the Interp, which exists after the instance.
    let self = null;
    const imports = {};
    if (WebAssembly.Module.imports(mod).some((i) => i.module === "ztcl_host")) {
      imports.ztcl_host = {
        output: (ptr, len) => self._live(ptr, len),
        dom: (op, h, a, aLen, b, bLen) => self._domHost.call(op, h, a, aLen, b, bLen),
        web: (op, h, a, aLen, b, bLen) => self._web.call(op, h, a, aLen, b, bLen),
        now_ms: () => self._now(),
        zone: (ptr, len) => self._zone(ptr, len),
      };
    }
    // A build with `-Dcext-wasm` imports `ztcl_cext.call` for the commands of
    // the C packages of loadPackage().
    if (WebAssembly.Module.imports(mod).some((i) => i.module === "ztcl_cext")) {
      imports.ztcl_cext = {
        call: (pkg, id, argc, argv, prec) => self._cextCall(pkg, id, argc, argv, prec),
        // A child interp with handle `h` goes: each package frees its interp.
        interp_gone: (h) => {
          for (const pkg of self._pkgs ?? []) if (pkg.x?.ztcl_cext_interp_free) pkg.x.ztcl_cext_interp_free(pkg.x.ztcl_cext_interp(h));
        },
      };
    }
    const instance = await WebAssembly.instantiate(mod, imports);
    self = new Interp(instance, options);
    return self;
  }

  constructor(instance, { computeLimit = null, memLimit = null, onOutput = null, allow = [], deny = [], clockPrecision = 1, point = false, domRoot = null, now = null, zone = null, localZone = null, packages = null, tcl = null, files = null, onEvents = null, domComputeLimit = 1000000, webComputeLimit = 1000000, webRoot = globalThis, web = null, media = null, screen = null } = {}) {
    this.x = instance.exports;
    this.h = this.x.ztcl_new();
    if (!this.h) throw new Error("ztcl_new: out of memory");
    // A worker of a browser has a smaller stack than a page. The module
    // begins with the limit for a worker.
    if (typeof WorkerGlobalScope === "undefined") this.x.ztcl_on_page?.(this.h);
    // The module has no entropy source: seed rand() from the host.
    this.x.ztcl_set_seed?.(this.h, BigInt(globalThis.crypto.getRandomValues(new Uint32Array(1))[0]));
    // Without the option, the module follows Tcl 9.1, or the release that
    // its bundle names.
    if (tcl != null) {
      const t = encoder.encode(String(tcl));
      const p = this.x.ztcl_alloc(t.length || 1);
      if (!p) throw new Error("ztcl_alloc: out of memory");
      new Uint8Array(this.x.memory.buffer, p, t.length).set(t);
      const rc = this.x.ztcl_set_tcl_version(this.h, p, t.length);
      this.x.ztcl_free(p, t.length || 1);
      if (rc === 1) throw new Error(`tcl: bad Tcl version "${tcl}": must be 8.6 or 9.1`);
      if (rc !== 0) throw new Error("ztcl_set_tcl_version: out of memory");
    }
    if (point && !this.x.ztcl_point_install) throw new Error("point: this module has no point procs (use ztcl-simd.wasm)");
    if (point && !this.x.ztcl_point_install(this.h)) throw new Error("ztcl_point_install: out of memory");
    this.computeLimit = computeLimit;
    this.onOutput = onOutput;
    if (memLimit != null) this.memLimit = memLimit;
    // `clock` reads the time of the host (`now`, milliseconds since 1970,
    // Date.now by default) and the TZif bytes of a zone (`zone(name)`,
    // a Uint8Array or null). The local zone is the zone of the person at
    // the page (`localZone`, the zone of Intl by default), with the bytes
    // of `zone`.
    this._now = now ?? (() => Date.now());
    this._zoneOf = zone;
    this._localZone = localZone;
    // `clock` is on by default in a module with the clock of the host
    // (ztcl#2556); `deny: ["clock"]` keeps it off.
    if (allow.includes("clock") && !this.x.ztcl_clock_allow) throw new Error("clock: this module has no clock (use ztcl-host.wasm)");
    if (this.x.ztcl_clock_allow && !deny.includes("clock")) {
      if (this.x.ztcl_clock_allow(this.h) !== 0) throw new Error("ztcl_clock_allow: out of memory");
      // The step of the times in microseconds: 1000 gives multiples of
      // 1 ms to a page that runs scripts it does not trust.
      if (clockPrecision !== 1) this.x.ztcl_clock_precision(this.h, clockPrecision);
    }
    allow = allow.filter((c) => c !== "clock");
    // `event` (`after`, `after idle`, `update`) in ztcl-host.wasm. The
    // events run from setTimeout on the clock `now`, and `onEvents` gets
    // the { ok, result, output } of each run.
    this.onEvents = onEvents;
    this._timer = null;
    this._kickTimer = null;
    // `mic` (`ztcl::audio listen`) in ztcl-host.wasm. The blocks of
    // samples go to the scripts in the run of the events, so `mic` turns
    // on `event` too.
    this._media = media;
    this._mic = null;
    if (allow.includes("mic")) {
      if (!this.x.ztcl_mic_allow) throw new Error("mic: this module has no sound input (use ztcl-host.wasm)");
      if (this.x.ztcl_mic_allow(this.h) !== 0) throw new Error("ztcl_mic_allow: out of memory");
      allow = allow.filter((c) => c !== "mic");
      if (!allow.includes("event")) allow = [...allow, "event"];
    }
    // `screen` (`ztcl::screen capture -command`) in ztcl-host.wasm. The
    // picture comes from `screen()`, a function that gives the bytes of a
    // PNG: by default one frame of getDisplayMedia, where the user picks
    // the screen. The result goes to the script in the run of the
    // events, so `screen` turns on `event` too.
    this._screen = screen ?? (() => grabScreen(this._media ?? globalThis));
    this._screenOn = false;
    if (allow.includes("screen")) {
      if (!this.x.ztcl_screen_allow) throw new Error("screen: this module has no screenshot (use ztcl-host.wasm)");
      if (this.x.ztcl_screen_allow(this.h) !== 0) throw new Error("ztcl_screen_allow: out of memory");
      this._screenOn = true;
      allow = allow.filter((c) => c !== "screen");
      if (!allow.includes("event")) allow = [...allow, "event"];
    }
    if (allow.includes("event")) {
      if (!this.x.ztcl_events_allow) throw new Error("event: this module has no event loop (use ztcl-host.wasm)");
      if (this.x.ztcl_events_allow(this.h) !== 0) throw new Error("ztcl_events_allow: out of memory");
      this._events = true;
      allow = allow.filter((c) => c !== "event");
    }
    if (allow.includes("dom")) {
      if (!this.x.ztcl_dom_allow) throw new Error("dom: this module has no DOM access (use ztcl-host.wasm)");
      const root = domRoot ?? globalThis.document?.body;
      if (!root) throw new Error("dom: no domRoot and no document.body");
      // Each script of `dom on` has its own compute limit.
      this.domComputeLimit = domComputeLimit;
      this._domHost = new DomHost({ exports: this.x, alloc: (n) => this.x.ztcl_alloc(n), root, html: allow.includes("dom-html"), kick: () => this._kick() });
      allow = allow.filter((c) => c !== "dom-html");
      if (this.x.ztcl_dom_allow(this.h) !== 0) throw new Error("ztcl_dom_allow: out of memory");
      allow = allow.filter((c) => c !== "dom");
    }
    const groups = allow.filter((c) => c.startsWith("web:"));
    if (groups.length) {
      if (!this.x.ztcl_web_allow) throw new Error(`${groups[0]}: this module has no Web API bridge (use ztcl-host.wasm)`);
      if (!web?.Bridge) throw new Error(`${groups[0]}: give the module ztcl-web.mjs as the option web`);
      this._webBridge = web;
      this.webComputeLimit = webComputeLimit;
      this._web = new web.Bridge(this, { groups: groups.map((c) => c.slice(4)), root: webRoot });
      if (this.x.ztcl_web_allow(this.h) !== 0) throw new Error("ztcl_web_allow: out of memory");
      if (groups.includes("web:serial") && this.x.ztcl_web_serial_allow(this.h) !== 0) throw new Error("ztcl_web_serial_allow: out of memory");
      if (groups.includes("web:usb") && this.x.ztcl_web_usb_allow(this.h) !== 0) throw new Error("ztcl_web_usb_allow: out of memory");
      // The Tcl wrapper of each group, such as web::bluetooth:: (src/web/).
      for (const g of groups) {
        const t = encoder.encode(g.slice(4));
        const p = this.x.ztcl_alloc(t.length || 1);
        if (!p) throw new Error("ztcl_alloc: out of memory");
        new Uint8Array(this.x.memory.buffer, p, t.length).set(t);
        const rc = this.x.ztcl_web_lib(this.h, p, t.length);
        this.x.ztcl_free(p, t.length || 1);
        if (rc === 1) throw new Error(`ztcl_web_lib ${g}: ${this._text(this.x.ztcl_result_ptr(this.h), this.x.ztcl_result_len(this.h))}`);
      }
      allow = allow.filter((c) => !c.startsWith("web:"));
    }
    if (files) this.setFiles(files);
    if (allow.length) {
      // The bits of src/caps.zig: interp 2, file 16.
      const bits = { interp: 2, file: 16 };
      const bad = allow.filter((c) => !(c in bits));
      if (bad.length || !this.x.ztcl_allow) throw new Error(`ztcl_allow: this module has no capability ${bad.join(", ") || allow.join(", ")}`);
      const rc = this.x.ztcl_allow(this.h, allow.reduce((m, c) => m | bits[c], 0));
      if (rc === 2) throw new Error(`ztcl_allow: this module has no capability ${allow.join(", ")}`);
      if (rc !== 0) throw new Error("ztcl_allow: out of memory");
    }
    if (packages) this._addLoad(packages);
    this._setPlatform();
  }

  // Sets tcl_platform to the values of the host, as the ztcl program
  // does: os web in a page, the os of the process in Node.js, and
  // machine wasm32 (#2539).
  _setPlatform() {
    const os = nodeModule("os");
    const p = globalThis.process?.platform;
    const v = { platform: "unix", os: "web", osVersion: "0", machine: "wasm32", user: "", byteOrder: "littleEndian", wordSize: "4", pointerSize: "4", engine: "ztcl", pathSeparator: ":" };
    if (os && p) {
      const names = { linux: "Linux", darwin: "Darwin", win32: "Windows NT", freebsd: "FreeBSD", openbsd: "OpenBSD", netbsd: "NetBSD", sunos: "SunOS", aix: "AIX" };
      v.os = names[p] ?? p;
      v.osVersion = os.release();
      try { v.user = os.userInfo().username; } catch { v.user = ""; }
      if (p === "win32") { v.platform = "windows"; v.pathSeparator = ";"; }
    }
    const q = (s) => "{" + s.replace(/[{}\\]/g, "") + "}";
    const r = this.eval("array set tcl_platform {" + Object.entries(v).map(([k, x]) => k + " " + q(x)).join(" ") + "}");
    if (!r.ok) throw new Error("tcl_platform: " + r.result);
  }

  /// The size in bytes of the scripts and files of a bundle. Zero for a
  /// module with no bundle.
  get bundleSize() {
    return this.x.ztcl_bundle_size?.() ?? 0;
  }

  /// Runs the scripts of a bundle (`ztcl build --wasm`) in order.
  /// Returns { ok, result, output } as eval() does. On an error,
  /// `result` is "name:line: message". The compute limit applies to all
  /// the scripts of the call together.
  run() {
    if (!this.bundleSize) throw new Error("the module has no bundle");
    return this._call(() => this.x.ztcl_bundle_run(this.h));
  }

  /// The memory limit in bytes. ztcl_new sets 2 GiB.
  set memLimit(bytes) {
    this.x.ztcl_set_mem_limit(this.h, bytes);
    this._mem = bytes;
  }

  get memLimit() {
    return this._mem ?? 2 ** 31;
  }

  /// The size of the linear memory in bytes. It is the peak of the
  /// instance, because the memory never shrinks.
  get memorySize() {
    return this.x.memory.buffer.byteLength;
  }

  /// Runs a script. Returns { ok, result, output }. `result` is the
  /// value of the script or the error message. The compute limit applies
  /// to each call.
  eval(script) {
    const x = this.x;
    if (this._depth) return this._evalIn(script);
    const r = this._call(() => {
      const bytes = encoder.encode(script);
      const ptr = x.ztcl_alloc(bytes.length || 1);
      if (!ptr) throw new Error("ztcl_alloc: out of memory");
      new Uint8Array(x.memory.buffer, ptr, bytes.length).set(bytes);
      const rc = x.ztcl_eval(this.h, ptr, bytes.length);
      x.ztcl_free(ptr, bytes.length || 1);
      return rc;
    });
    if (this._screenOn) this._screenPump();
    if (this._events) this._schedule();
    return r;
  }

  /// Calls the command `words[0]` with the other words as its arguments,
  /// with no script text (ztcl#1516): each argument is one word, as it
  /// is, so a value with spaces, braces, `[`, or `$` cannot run a
  /// command. Gives the result as a string. An error throws a TclError
  /// with `code` and `info`. See wordText() for the types of arguments.
  call(...words) {
    const r = this._callWords(words.map(wordText));
    if (!r.ok) throw new TclError(r.result, r.code, r.info);
    return r.result;
  }

  /// The commands of the interpreter as methods: `tcl.NAME(...args)`
  /// calls `NAME`, and `tcl.NAME.SUB(...args)` calls `NAME SUB`, as in
  /// `tcl.package.require("Tk")` or `tcl.string.length("abc")`. A name
  /// with `::` goes in brackets: `tcl["ztcl::vt"](...)`.
  get tcl() {
    this._tclProxy ??= commandProxy((words) => this.call(...words));
    return this._tclProxy;
  }

  // Runs the texts `words` as one command. Gives { ok, result, output,
  // code, info }, with `code` and `info` for an error.
  _callWords(words) {
    const x = this.x;
    if (typeof x.ztcl_call !== "function") throw new Error("call: this ztcl.wasm has no ztcl_call");
    if (this._depth) throw new Error("call: not inside a command of a C package; use eval()");
    if (words.length === 0) throw new TypeError("call: no command name");
    const r = this._call(() => {
      const n = words.length;
      const bytes = words.map((w) => encoder.encode(w));
      const ptrs = bytes.map((b) => {
        const p = x.ztcl_alloc(b.length || 1);
        if (!p) throw new Error("ztcl_alloc: out of memory");
        new Uint8Array(x.memory.buffer, p, b.length).set(b);
        return p;
      });
      // Two arrays of u32: the addresses and the lengths of the words.
      const table = x.ztcl_alloc(8 * n);
      if (!table) throw new Error("ztcl_alloc: out of memory");
      const view = new Uint32Array(x.memory.buffer, table, 2 * n);
      ptrs.forEach((p, i) => (view[i] = p));
      bytes.forEach((b, i) => (view[n + i] = b.length));
      const rc = x.ztcl_call(this.h, n, table, table + 4 * n);
      ptrs.forEach((p, i) => x.ztcl_free(p, bytes[i].length || 1));
      x.ztcl_free(table, 8 * n);
      return rc;
    });
    if (!r.ok) {
      x.ztcl_error_get(this.h, 0);
      r.code = this._text(x.ztcl_result_ptr(this.h), x.ztcl_result_len(this.h));
      x.ztcl_error_get(this.h, 1);
      r.info = this._text(x.ztcl_result_ptr(this.h), x.ztcl_result_len(this.h));
    }
    if (this._screenOn) this._screenPump();
    if (this._events) this._schedule();
    return r;
  }

  /// Runs the events that are due at `now` (milliseconds on the clock of
  /// the option `now`), after `allow: ["event"]`. Returns { ok, result,
  /// output }. A timer of setTimeout calls it for each due event, so a
  /// page calls it only to run the events at a time of its own.
  runEvents(now = this._now()) {
    if (!this._events && !this._domHost && !this._web) throw new Error('runEvents: no allow: ["event"], ["dom"], or a group of "web:"');
    const r = { ok: true, result: "", output: "" };
    const add = (one) => {
      if (!one.ok && r.ok) [r.ok, r.result] = [false, one.result];
      else if (r.ok) r.result = one.result;
      r.output += one.output;
    };
    // The DOM events of `dom on`, in the order of the page.
    for (const ev of this._domHost?.take() ?? []) add(this._domEvent(ev));
    // The results of the promises of `web::call -command` and the events
    // of `web::on`, in their order.
    for (const ev of this._web?.take() ?? []) add(this._webEvent(ev));
    if (this._events) {
      add(this._call(() => this.x.ztcl_run_events(this.h, now)));
      this._schedule();
    }
    return r;
  }

  // Runs the script of one DOM event with its own compute limit.
  _domEvent({ script, vals }) {
    const x = this.x;
    return this._call(() => {
      const s = encoder.encode(script);
      const v = encoder.encode(vals.join("\0"));
      const sp = x.ztcl_alloc(s.length || 1);
      const vp = x.ztcl_alloc(v.length || 1);
      if (!sp || !vp) throw new Error("ztcl_alloc: out of memory");
      new Uint8Array(x.memory.buffer, sp, s.length).set(s);
      new Uint8Array(x.memory.buffer, vp, v.length).set(v);
      const rc = x.ztcl_dom_event(this.h, sp, s.length, vp, v.length);
      x.ztcl_free(sp, s.length || 1);
      x.ztcl_free(vp, v.length || 1);
      return rc;
    }, this.domComputeLimit);
  }

  // Runs the script of one event of `web::` with its own compute limit.
  _webEvent({ script, vals, subst = false }) {
    const x = this.x;
    return this._call(() => {
      const s = encoder.encode(script);
      const v = this._webBridge.encodeReply(vals);
      const sp = x.ztcl_alloc(s.length || 1);
      const vp = x.ztcl_alloc(v.length);
      if (!sp || !vp) throw new Error("ztcl_alloc: out of memory");
      new Uint8Array(x.memory.buffer, sp, s.length).set(s);
      new Uint8Array(x.memory.buffer, vp, v.length).set(v);
      const rc = x.ztcl_web_event(this.h, sp, s.length, vp, v.length, subst ? 1 : 0);
      x.ztcl_free(sp, s.length || 1);
      x.ztcl_free(vp, v.length);
      return rc;
    }, this.webComputeLimit);
  }

  // Starts each screenshot that waits for the page, and ends it with the
  // PNG of `screen()` or with its failure: NotAllowedError is a denial,
  // AbortError a cancel. The script runs in the next run of the events.
  _screenPump() {
    const x = this.x;
    for (let job = x.ztcl_screen_next(this.h); job; job = x.ztcl_screen_next(this.h)) {
      const end = (code, bytes) => {
        if (!this.h) return;
        const p = x.ztcl_alloc(bytes.length || 1);
        if (!p) throw new Error("ztcl_alloc: out of memory");
        new Uint8Array(x.memory.buffer, p, bytes.length).set(bytes);
        x.ztcl_screen_done(this.h, job, p, bytes.length, code);
        x.ztcl_free(p, bytes.length || 1);
        this._kick();
      };
      Promise.resolve()
        .then(() => this._screen())
        .then(
          (png) => end(0, png instanceof Uint8Array ? png : new Uint8Array(png)),
          (e) => end(e?.name === "NotAllowedError" ? 1 : e?.name === "AbortError" ? 2 : 3, encoder.encode(String(e?.message ?? e))),
        );
    }
  }

  // Runs the queue of DOM events from a timer of setTimeout.
  _kick() {
    if (this._kickTimer !== null || !this.h) return;
    this._kickTimer = setTimeout(() => {
      this._kickTimer = null;
      if (!this.h) return;
      const r = this.runEvents();
      if (this.onEvents) this.onEvents(r);
    }, 0);
  }

  // Sets the timer for the next event, or clears it when no event exists.
  // A timer of setTimeout can fire a little before its time on the clock
  // `now` (Node 22 fires up to 1 ms early): then no event is due, and the
  // timer is set again, with no run and no call of onEvents.
  _schedule() {
    if (this._timer !== null) clearTimeout(this._timer);
    this._timer = null;
    if (!this.h) return;
    const left = this.x.ztcl_next_event(this.h, this._now());
    if (left < 0) return;
    this._timer = setTimeout(() => {
      this._timer = null;
      if (!this.h) return;
      const now = this._now();
      if (this.x.ztcl_next_event(this.h, now) > 0) return this._schedule();
      const r = this.runEvents(now);
      if (this.onEvents) this.onEvents(r);
    }, left);
  }

  /// The point proc `name` of a script, after `point: true`: its
  /// `outputs` (the names of the columns that it writes) and its
  /// run({ n, seed, inputs, feature, outputs }) runs the proc over n
  /// points: `inputs` maps field names (x, y, z, width, height, speed,
  /// flow, layer, path, dist) to Float64Array columns, `feature` is a
  /// Uint8Array of feature numbers, and `outputs` maps output names
  /// (offset, move_x, move_y, width, flow, speed, skip) to Float64Array
  /// columns with the start values. run() writes the new values into
  /// `outputs` and returns the compute units. The compute limit applies
  /// to each call.
  pointProc(name) {
    const x = this.x;
    const bytes = encoder.encode(name);
    const ptr = x.ztcl_alloc(bytes.length || 1);
    new Uint8Array(x.memory.buffer, ptr, bytes.length).set(bytes);
    const id = x.ztcl_point_compile(this.h, ptr, bytes.length);
    x.ztcl_free(ptr, bytes.length || 1);
    if (!id) throw new Error(this._text(x.ztcl_result_ptr(this.h), x.ztcl_result_len(this.h)));
    const mask = x.ztcl_point_outputs(this.h, id);
    return { outputs: POINT_OUTS.filter((_, k) => mask & (1 << k)), run: (points) => this._pointRun(id, points) };
  }

  _pointRun(id, { n, seed = 1, inputs = {}, feature = null, outputs = {} }) {
    const x = this.x;
    const size = (POINT_FIELDS.length + POINT_OUTS.length) * n * 8 + n;
    // ztcl_point_run reads f64 columns, so the block starts on 8 bytes.
    const raw = x.ztcl_alloc(size + 8);
    if (!raw) throw new Error("ztcl_alloc: out of memory");
    const ptr = (raw + 7) & ~7;
    try {
      let inMask = 0;
      let outMask = 0;
      const f64 = new Float64Array(x.memory.buffer, ptr, (POINT_FIELDS.length + POINT_OUTS.length) * n);
      POINT_FIELDS.forEach((f, k) => {
        if (f === "feature") {
          if (feature) {
            new Uint8Array(x.memory.buffer, ptr + (POINT_FIELDS.length + POINT_OUTS.length) * n * 8, n).set(feature.subarray(0, n));
            inMask |= 1 << k;
          }
        } else if (inputs[f]) {
          f64.set(inputs[f].subarray(0, n), k * n);
          inMask |= 1 << k;
        }
      });
      POINT_OUTS.forEach((o, k) => {
        if (outputs[o]) {
          f64.set(outputs[o].subarray(0, n), (POINT_FIELDS.length + k) * n);
          outMask |= 1 << k;
        }
      });
      x.ztcl_set_compute_limit(this.h, this.computeLimit == null ? NO_LIMIT : BigInt(this.computeLimit));
      const units = x.ztcl_point_run(this.h, id, ptr, n, seed, inMask, outMask);
      if (units === -1n) throw new Error("compute limit reached");
      if (units < 0n) throw new Error(`ztcl_point_run: error ${units}`);
      const out = new Float64Array(x.memory.buffer, ptr, (POINT_FIELDS.length + POINT_OUTS.length) * n);
      POINT_OUTS.forEach((o, k) => {
        if (outputs[o]) outputs[o].set(out.subarray((POINT_FIELDS.length + k) * n, (POINT_FIELDS.length + k + 1) * n));
      });
      return Number(units);
    } finally {
      x.ztcl_free(raw, size + 8);
    }
  }

  /// The text of one `puts` of `ztcl-host.wasm`, at the time of the call.
  _live(ptr, len) {
    const text = this._text(ptr, len);
    this._liveOut += text;
    if (this.onOutput) this.onOutput(text);
  }

  // The import `ztcl_host.zone`: the TZif bytes of a zone name. The empty
  // name is the local zone.
  _zone(ptr, len) {
    let name = this._text(ptr, len);
    if (name === "") name = this._localZone ?? globalThis.Intl?.DateTimeFormat().resolvedOptions().timeZone ?? "";
    if (name === "") return 1;
    const bytes = this._zoneOf?.(name);
    if (!bytes || !bytes.length) return 1;
    const p = this.x.ztcl_alloc(bytes.length);
    if (!p) return 1;
    new Uint8Array(this.x.memory.buffer, p, bytes.length).set(bytes);
    const slot = new Uint32Array(this.x.memory.buffer, this.x.ztcl_zone_reply(), 2);
    slot[0] = p;
    slot[1] = bytes.length;
    return 0;
  }

  _call(f, limit = this.computeLimit) {
    const x = this.x;
    if (!this.h) throw new Error("the interpreter is closed");
    const units = limit == null ? NO_LIMIT : BigInt(limit);
    x.ztcl_set_compute_limit(this.h, units);
    this._liveOut = "";
    let rc;
    try {
      rc = f();
    } catch (e) {
      if (!isCrash(e)) throw e;
      this._abandon();
      throw new Error(`${e.message} (the interpreter crashed and is closed)`, { cause: e });
    }
    const result = this._text(x.ztcl_result_ptr(this.h), x.ztcl_result_len(this.h));
    const kept = this._text(x.ztcl_output_ptr(this.h), x.ztcl_output_len(this.h));
    x.ztcl_output_clear(this.h);
    if (kept && this.onOutput) this.onOutput(kept);
    if (x.ztcl_mic_rate) this._micSync();
    return { ok: rc === 0, result, output: this._liveOut + kept };
  }

  // Starts or stops the microphone when the rate of `ztcl::audio
  // listen` changes (src/wasm.zig, micOpen). The samples of each block
  // go into the ring of the module, and a run of the events gives them
  // to the script.
  _micSync() {
    const rate = this.h ? this.x.ztcl_mic_rate(this.h) : 0;
    if ((this._mic?.rate ?? 0) === rate) return;
    this._mic?.stop();
    this._mic = null;
    if (!rate) return;
    const mic = { rate, stop: () => { mic.stopped = true; }, stopped: false };
    this._mic = mic;
    startMic(rate, this._media ?? globalThis, (block) => this._micPush(mic, block)).then(
      (stop) => { if (mic.stopped) stop(); else mic.stop = stop; },
      (e) => { if (this._mic === mic && this.onEvents) this.onEvents({ ok: false, result: `mic: ${e?.message ?? e}`, output: "" }); },
    );
  }

  // Copies one block of samples (a Float32Array) into the ring.
  _micPush(mic, block) {
    if (mic.stopped || this._mic !== mic || !this.h) return;
    const x = this.x;
    const bytes = block.length * 4;
    if (!this._micBuf || this._micBuf.len < bytes) {
      if (this._micBuf) x.ztcl_free(this._micBuf.ptr, this._micBuf.len);
      const ptr = x.ztcl_alloc(bytes);
      if (!ptr) return;
      this._micBuf = { ptr, len: bytes };
    }
    new Float32Array(x.memory.buffer, this._micBuf.ptr, block.length).set(block);
    x.ztcl_mic_push(this.h, this._micBuf.ptr, block.length);
    this._kick();
  }

  /// Loads a C package that `zig cc -target wasm32-wasi` built with
  /// libztclstubs.a (docs/dev/cext-tasks/04w-wasm-bridge.md), and runs
  /// its init function, for example "Sqlite3_Init". The module needs a
  /// ztcl library built with `-Dcext-wasm`. `wasi` is the import object of
  /// `wasi_snapshot_preview1`, for example the wasiImport of a WASI of
  /// Node.js. With no `wasi`, the package gets no files: each call of
  /// WASI gives ENOSYS, except the clock, random bytes, and an empty list
  /// of preopened folders.
  async loadPackage(source, { init, wasi = null } = {}) {
    const mod = source instanceof WebAssembly.Module ? source : await WebAssembly.compile(source);
    const r = this._loadModule(mod, init, wasi);
    if (!r.ok) throw new Error(`${init}: ${r.result}`);
  }

  // Makes an instance of the package module `mod` and runs `init`. The
  // instance is made at once, so the `load` command can call it. Gives
  // { ok, result } with the result of the init function.
  _loadModule(mod, init, wasi) {
    if (!this.x.ztcl_cext_command) throw new Error("loadPackage: this module has no C packages (build with -Dcext-wasm)");
    if (!init) throw new Error("loadPackage: no init function");
    const index = (this._pkgs ??= []).length;
    const pkg = { x: null, index };
    const imports = { ztcl: this._cextImports(pkg), wasi_snapshot_preview1: wasi ?? noWasi(pkg) };
    const instance = new WebAssembly.Instance(mod, imports);
    pkg.x = instance.exports;
    if (typeof pkg.x[init] !== "function") throw new Error(`loadPackage: the module has no export ${init}`);
    pkg.side = this._side(pkg.x);
    if (wasi?.initialize) wasi.initialize(instance);
    else pkg.x._initialize?.();
    this._pkgs.push(pkg);
    const ip = pkg.x.ztcl_cext_interp(this.h);
    pkg.ip = ip;
    const rc = pkg.x[init](ip);
    // ztcl_cext_result can grow the memory, so the view comes after it.
    const r = pkg.x.ztcl_cext_result(ip);
    return { ok: rc === 0, result: this._argText(pkg.side, r >>> 2, 0) };
  }

  /// Makes command `name` that runs `fn(args)` in JavaScript. The module
  /// needs a ztcl library built with `-Dcext-wasm`. `args` has the words
  /// after the name, as strings. `fn` gives the result, or throws an
  /// Error for a Tcl error with its message. In `fn`, eval() runs the
  /// script in the frame of the caller of the command.
  defineCommand(name, fn) {
    if (!this.x.ztcl_cext_command) throw new Error("defineCommand: this module has no C packages (build with -Dcext-wasm)");
    this._zside ??= this._side(this.x);
    const index = (this._pkgs ??= []).length;
    this._pkgs.push({ js: fn, index });
    const bytes = encoder.encode(name);
    const p = this._zside.xbuf(bytes.length);
    this._zside.view().u8.set(bytes, p);
    if (this.x.ztcl_cext_command(this.h, index, 0, p, bytes.length) !== 0) throw new Error("defineCommand: out of memory");
  }

  // Adds the command `load FILE ?PREFIX?` for the C packages of the
  // option `packages`. packages(file) gives a WebAssembly.Module, bytes,
  // or { module, wasi }, or null for no package.
  _addLoad(packages) {
    // The prefix of each loaded file. A file loads one time per interp.
    const loaded = new Map();
    this.defineCommand("load", (args) => {
      if (args.length < 1 || args.length > 3) throw new Error('wrong # args: should be "load fileName ?prefix? ?interp?"');
      const file = args[0];
      const init = initName(file, args[1]);
      const prefix = init.slice(0, -5);
      const had = loaded.get(file);
      if (had !== undefined) {
        if (!args[1] || had.toLowerCase() === prefix.toLowerCase()) return "";
        throw new Error(`file "${file}" is already loaded for package "${had}"`);
      }
      let got;
      try {
        got = packages(file);
      } catch (e) {
        throw new Error(`couldn't load file "${file}": ${e?.message ?? e}`);
      }
      if (!got) throw new Error(`couldn't load file "${file}": no such package`);
      if (got instanceof WebAssembly.Module || ArrayBuffer.isView(got) || got instanceof ArrayBuffer) got = { module: got };
      const mod = got.module instanceof WebAssembly.Module ? got.module : new WebAssembly.Module(got.module);
      const r = this._loadModule(mod, init, got.wasi ?? null);
      if (!r.ok) throw new Error(r.result);
      loaded.set(file, prefix);
      return r.result;
    });
  }

  // The text of argument `i` of an `Arg` array at word `w0` of `side`.
  // A list (kind 3) gives the text of a Tcl list.
  _argText(side, w0, i) {
    const v = side.view(), w = w0 + i * 4;
    const kind = v.u32[w], len = v.u32[w + 1];
    if (kind === 0) return tclDecode(v.u8.subarray(v.u32[w + 2], v.u32[w + 2] + len));
    if (kind === 3) {
      const e0 = v.u32[w + 2] >>> 2, parts = [];
      for (let j = 0; j < len; j++) {
        const k = side.view().u32[e0 + j * 4];
        const t = this._argText(side, e0, j);
        parts.push(k === 1 || k === 2 ? t : tclElement(t, j === 0));
      }
      return parts.join(" ");
    }
    const dv = new DataView(side.buf, (w + 2) << 2, 8);
    if (kind === 1) return String(dv.getBigInt64(0, true));
    return doubleText(dv.getFloat64(0, true));
  }

  // The bytes that `n` `Arg` records at word `w` of `side` need in the
  // other memory: the text, and the arrays of lists with room to align.
  _argSize(side, w, n) {
    const u32 = side.view().u32;
    let size = 0;
    for (let i = 0; i < n; i++) {
      const k = u32[w + i * 4], len = u32[w + i * 4 + 1];
      if (k === 0) size += len;
      else if (k === 3) size += 7 + len * 16 + this._argSize(side, u32[w + i * 4 + 2] >>> 2, len);
    }
    return size;
  }

  // Copies `n` `Arg` records at word `w` of `from` to word `d` of `to`.
  // Text and the arrays of lists go to byte `off` of `to` and after.
  // Gives the byte after the last copy.
  _argCopy(from, w, n, to, d, off) {
    const f = from.view(), t = to.view();
    for (let i = 0; i < n; i++) {
      const si = w + i * 4, di = d + i * 4;
      const k = f.u32[si], len = f.u32[si + 1], a = f.u32[si + 2];
      t.u32[di] = k; t.u32[di + 1] = len;
      if (k === 0) {
        t.u8.set(f.u8.subarray(a, a + len), off);
        t.u32[di + 2] = off; t.u32[di + 3] = 0;
        off += len;
      } else if (k === 3) {
        const at = (off + 7) & ~7;
        t.u32[di + 2] = at; t.u32[di + 3] = 0;
        off = this._argCopy(from, a >>> 2, len, to, at >>> 2, at + len * 16);
      } else {
        t.u32[di + 2] = a; t.u32[di + 3] = f.u32[si + 3];
      }
    }
    return off;
  }

  // Runs JavaScript command `fn` with the arguments at `argv` in ztcl.
  _jsCall(fn, argc, argv) {
    const zs = this._zside, w0 = argv >>> 2;
    const args = [];
    for (let i = 1; i < argc; i++) args.push(this._argText(zs, w0, i));
    let rc = 0, out;
    this._depth = (this._depth ?? 0) + 1;
    try {
      out = String(fn(args) ?? "");
    } catch (e) {
      rc = 1;
      out = String(e?.message ?? e);
    } finally {
      this._depth--;
    }
    const bytes = encoder.encode(out);
    const p = zs.xbuf(bytes.length);
    const v = zs.view();
    v.u8.set(bytes, p);
    v.u32[zs.reply] = 0; v.u32[zs.reply + 1] = bytes.length; v.u32[zs.reply + 2] = p; v.u32[zs.reply + 3] = 0;
    return rc;
  }

  // eval() inside a command of defineCommand: the script runs in the
  // frame of the caller, and the codes of Tcl stay.
  _evalIn(script) {
    const zs = this._zside;
    const bytes = encoder.encode(script);
    const p = zs.xbuf(bytes.length);
    zs.view().u8.set(bytes, p);
    const code = this.x.ztcl_cext_eval(this.h, p, bytes.length, 0);
    const result = this._argText(zs, zs.reply, 0);
    return { ok: code === 0, code, result, output: "" };
  }

  // Ends everything of the page that can call the module later.
  _quiet() {
    this._mic?.stop();
    this._mic = null;
    if (this._timer !== null) clearTimeout(this._timer);
    this._timer = null;
    if (this._kickTimer) clearTimeout(this._kickTimer);
    this._kickTimer = null;
    this._domHost?.close();
  }

  // Closes the interpreter after a crash, with no call of the module: it
  // stopped in the middle of a script, so its memory is not to be trusted.
  _abandon() {
    this._quiet();
    this._pkgs = [];
    this.h = 0;
  }

  /// Frees the interpreter. Drop the Interp after this call.
  close() {
    this._quiet();
    // The interp of each package goes first, so the delete procs of its
    // assoc data run.
    for (const pkg of this._pkgs ?? []) if (pkg.ip) pkg.x.ztcl_cext_interp_free(pkg.ip);
    this._pkgs = [];
    if (this.h) this.x.ztcl_delete(this.h);
    this.h = 0;
  }

  // The views of the memory of a side of the bridge (`side.x` is the
  // instance). A view is made again after the memory grows. The reply
  // record has a fixed address, and the exchange buffer moves only when
  // it grows, so the glue keeps both.
  _side(x) {
    const side = { x, buf: null, u8: null, u32: null, reply: x.ztcl_cext_reply() >>> 2, xb: 0, xcap: -1, args: 0, acap: -1 };
    side.view = () => {
      if (side.buf !== x.memory.buffer) {
        side.buf = x.memory.buffer;
        side.u8 = new Uint8Array(side.buf);
        side.u32 = new Uint32Array(side.buf);
      }
      return side;
    };
    // The address of an exchange buffer of at least `len` bytes.
    side.xbuf = (len) => {
      if (len > side.xcap) {
        side.xb = x.ztcl_cext_buf(Math.max(len, 2 * side.xcap, 256));
        side.xcap = Math.max(len, 2 * side.xcap, 256);
      }
      return side.xb;
    };
    return side;
  }

  // Copies the reply record of `from` to the reply of `to`. Text goes
  // into the exchange buffer of `to`.
  _cextReply(from, to) {
    const f = from.view().u32, r = from.reply;
    const kind = f[r], len = f[r + 1];
    if (kind === 3) {
      const off = to.xbuf(this._argSize(from, r, 1));
      this._argCopy(from, r, 1, to, to.reply, off);
      return;
    }
    if (kind === 0) {
      const p = f[r + 2];
      const dst = to.xbuf(len);
      const t = to.view();
      t.u8.set(from.u8.subarray(p, p + len), dst);
      const tr = to.reply;
      t.u32[tr] = 0; t.u32[tr + 1] = len; t.u32[tr + 2] = dst; t.u32[tr + 3] = 0;
      return;
    }
    const t = to.view().u32, tr = to.reply;
    t[tr] = kind; t[tr + 1] = len; t[tr + 2] = f[r + 2]; t[tr + 3] = f[r + 3];
  }

  // Copies `len` bytes at `ptr` of the package into the exchange buffer
  // of ztcl, with `extra` bytes of room after them.
  _toZtcl(p, ptr, len, extra = 0) {
    const z = this._zside;
    const zb = z.xbuf(len + extra);
    z.view().u8.set(p.view().u8.subarray(ptr, ptr + len), zb);
    return zb;
  }

  _cextImports(pkg) {
    const z = this.x;
    this._zside ??= this._side(z);
    const zs = this._zside;
    return {
      cmd_create: (h, id, ptr, len) => z.ztcl_cext_command(h, pkg.index, id, this._toZtcl(pkg.side, ptr, len), len),
      cmd_delete: (h, ptr, len) => {
        const rc = z.ztcl_cext_delete(h, this._toZtcl(pkg.side, ptr, len), len);
        if (rc !== 0) this._cextReply(zs, pkg.side);
        return rc;
      },
      eval: (h, ptr, len, flags) => {
        const rc = z.ztcl_cext_eval(h, this._toZtcl(pkg.side, ptr, len), len, flags);
        this._cextReply(zs, pkg.side);
        return rc;
      },
      // The error state of ztcl after an error, into the reply.
      err_get: (h) => {
        if (!z.ztcl_cext_err_get || z.ztcl_cext_err_get(h) !== 0) return 1;
        this._cextReply(zs, pkg.side);
        return 0;
      },
      // The error state of a command of the package: a list Arg.
      err_set: (h, arg) => {
        if (!z.ztcl_cext_err_set) return 1;
        const ps = pkg.side, a = arg >>> 2;
        const zb = zs.xbuf(this._argSize(ps, a, 1));
        this._argCopy(ps, a, 1, zs, zs.reply, zb);
        return z.ztcl_cext_err_set(h, zs.reply << 2);
      },
      // The typed call: operation `op` (zside.Op) with `n` Args at `arg`.
      // The Args go to the exchange buffer of ztcl, and their text after them.
      call: (h, op, arg, n) => {
        if (!z.ztcl_cext_call) return 1;
        const ps = pkg.side, a = arg >>> 2;
        const zb = (zs.xbuf(n * 16 + 8 + this._argSize(ps, a, n)) + 7) & ~7;
        this._argCopy(ps, a, n, zs, zb >>> 2, zb + n * 16);
        const rc = z.ztcl_cext_call(h, op, zb, n, pkg.index);
        this._cextReply(zs, ps);
        return rc;
      },
      pkg_provide: (h, ptr, len, vptr, vlen) => {
        if (!z.ztcl_cext_provide) return 0;
        const zb = this._toZtcl(pkg.side, ptr, len, vlen);
        zs.view().u8.set(pkg.side.view().u8.subarray(vptr, vptr + vlen), zb + len);
        const rc = z.ztcl_cext_provide(h, zb, len, zb + len, vlen);
        if (rc !== 0) this._cextReply(zs, pkg.side);
        return rc;
      },
    };
  }

  // The import `ztcl_cext.call`: copies the arguments into the package
  // and runs the command there.
  _cextCall(pkgIndex, id, argc, argv, prec) {
    const pkg = this._pkgs[pkgIndex];
    if (pkg.js) return this._jsCall(pkg.js, argc, argv);
    const ps = pkg.side;
    // The package keeps its own copy of `tcl_precision`.
    if (ps.prec !== prec) {
      ps.x.ztcl_cext_precision?.(prec);
      ps.prec = prec;
    }
    const zs = this._zside.view();
    const src = zs.u32, s0 = argv >>> 2;
    let total = 0;
    for (let i = 0; i < argc; i++) {
      const k = src[s0 + i * 4];
      if (k === 0) total += src[s0 + i * 4 + 1];
      else if (k === 3) total += this._argSize(this._zside, s0 + i * 4, 1);
    }
    let off = ps.xbuf(total);
    if (argc > ps.acap) {
      ps.acap = Math.max(argc, 16);
      ps.args = ps.x.ztcl_cext_args(ps.acap);
    }
    const p = ps.view();
    const dst = p.u32, d0 = ps.args >>> 2;
    const zu8 = zs.u8, pu8 = p.u8;
    for (let i = 0; i < argc; i++) {
      const si = s0 + i * 4, di = d0 + i * 4;
      const k = src[si], len = src[si + 1];
      dst[di] = k; dst[di + 1] = len;
      if (k === 0) {
        const a = src[si + 2];
        if (len < 16) for (let j = 0; j < len; j++) pu8[off + j] = zu8[a + j];
        else pu8.set(zu8.subarray(a, a + len), off);
        dst[di + 2] = off; dst[di + 3] = 0;
        off += len;
      } else if (k === 3) {
        off = this._argCopy(this._zside, si, 1, ps, di, off);
      } else {
        dst[di + 2] = src[si + 2]; dst[di + 3] = src[si + 3];
      }
    }
    const rc = ps.x.ztcl_cext_dispatch(id, argc);
    this._cextReply(ps, this._zside);
    return rc;
  }

  _text(ptr, len) {
    // An empty slice of Zig can have any address, such as the -1 of an
    // empty result of a child interpreter.
    if (!len) return "";
    return decoder.decode(new Uint8Array(this.x.memory.buffer, ptr >>> 0, len));
  }

  /// Gives the scripts the files of `files`, an object of names and
  /// bytes (a Uint8Array or an ArrayBuffer), for the capability `file`:
  /// `open name rb` reads them. They take the place of the files of a
  /// bundle.
  setFiles(files) {
    const x = this.x;
    if (!x.ztcl_files_set) throw new Error("files: this module has no ztcl_files_set");
    const parts = [encoder.encode("ZTB1")];
    const names = Object.keys(files);
    const u32 = (n) => { const b = new Uint8Array(4); new DataView(b.buffer).setUint32(0, n, true); return b; };
    parts.push(u32(names.length));
    for (const n of names) {
      const name = encoder.encode(n);
      const data = files[n] instanceof Uint8Array ? files[n] : new Uint8Array(files[n]);
      parts.push(Uint8Array.of(1), u32(name.length), u32(data.length), name, data);
    }
    const len = parts.reduce((s, p) => s + p.length, 0);
    const p = x.ztcl_alloc(len || 1);
    if (!p) throw new Error("ztcl_alloc: out of memory");
    let at = p;
    for (const part of parts) { new Uint8Array(x.memory.buffer, at, part.length).set(part); at += part.length; }
    const rc = x.ztcl_files_set(this.h, p, len);
    x.ztcl_free(p, len || 1);
    if (rc !== 0) throw new Error("ztcl_files_set: out of memory");
  }

  /// The names of the files that the scripts wrote, in a build with
  /// files in memory (ztcl-shell.wasm).
  fileNames() {
    const x = this.x;
    if (!x.ztcl_file_names || x.ztcl_file_names(this.h) !== 0) return [];
    return this._text(x.ztcl_result_ptr(this.h), x.ztcl_result_len(this.h)).split("\n").filter(Boolean);
  }

  /// A copy of the bytes of a file that a script wrote, or null.
  readFile(name) {
    const x = this.x;
    if (!x.ztcl_file_get) return null;
    const t = encoder.encode(name);
    const p = x.ztcl_alloc(t.length || 1);
    new Uint8Array(x.memory.buffer, p, t.length).set(t);
    const rc = x.ztcl_file_get(this.h, p, t.length);
    x.ztcl_free(p, t.length || 1);
    if (rc !== 0) return null;
    return new Uint8Array(x.memory.buffer, x.ztcl_result_ptr(this.h), x.ztcl_result_len(this.h)).slice();
  }
}

/// Runs the scripts of a bundle in a new interpreter and closes it.
/// `module` is a source as for compile(). Options are as for
/// Interp.create. Returns { ok, result, output }.
export async function run(module, options = {}) {
  const tcl = await Interp.create(module, options);
  try {
    return tcl.run();
  } finally {
    tcl.close();
  }
}

/// Runs scripts in a Web Worker, so a long script does not block the
/// page. stop() ends the worker and the script in it. The next eval()
/// starts a new worker with a new interpreter.
export class WorkerInterp {
  /// `wasm` is the URL of ztcl.wasm, and it can be left out. Options
  /// are as for Interp.create.
  constructor(wasm, options = {}) {
    if (isOptions(wasm)) [wasm, options] = [undefined, wasm];
    const { computeLimit = null, memLimit = null, onOutput = null, allow = [], deny = [], files = null } = options;
    this.wasm = new URL(wasm ?? wasmURL(), globalThis.location?.href).href;
    // The capabilities and the files of the interpreter in the worker.
    this.setup = { allow, deny, files };
    this.computeLimit = computeLimit;
    this.memLimit = memLimit;
    this.onOutput = onOutput;
    this.worker = null;
    this.pending = new Map();
    this.next = 1;
  }

  _start() {
    // A browser starts a worker only from a URL of the same origin as
    // the page. When this file comes from a CDN, a small worker from a
    // blob URL imports the worker file. Bundlers find the second form.
    const here = new URL(import.meta.url);
    if (globalThis.location && here.origin !== globalThis.location.origin) {
      const url = new URL("ztcl-worker.mjs", here.href.replace(/[^/]*$/, ""));
      const blob = new Blob([`import ${JSON.stringify(url.href)};`], { type: "text/javascript" });
      this.worker = new Worker(URL.createObjectURL(blob), { type: "module" });
    } else {
      this.worker = new Worker(new URL("./ztcl-worker.mjs", import.meta.url), { type: "module" });
    }
    this.worker.onmessage = ({ data }) => {
      const p = this.pending.get(data.id);
      if (!p) return;
      // The text of a `puts` of the script that runs now.
      if (data.chunk != null) {
        if (this.onOutput) this.onOutput(data.chunk);
        return;
      }
      this.pending.delete(data.id);
      if (data.error) p.reject(new Error(data.error));
      else {
        if (p.call) {
          if (data.ok) p.resolve(data.result);
          else p.reject(new TclError(data.result, data.code, data.info));
        } else p.resolve({ ok: data.ok, result: data.result, output: data.output, memorySize: data.memorySize, files: data.files });
      }
    };
    this.worker.onerror = (e) => this._fail(e.message || "the worker failed");
    this.worker.postMessage({ init: this.wasm, setup: this.setup });
  }

  /// Runs a script in the worker. Returns a promise of
  /// { ok, result, output, memorySize, files }. With `{ collect: true }`,
  /// `files` is an object of the names and the bytes of the files that
  /// the scripts wrote (in ztcl-shell.wasm).
  eval(script, { collect = false } = {}) {
    if (!this.worker) this._start();
    const id = this.next++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.worker.postMessage({ id, script, collect, computeLimit: this.computeLimit, memLimit: this.memLimit });
    });
  }

  /// Calls a command in the worker, as Interp.call does. Returns a
  /// promise of the result; an error rejects it with a TclError.
  call(...words) {
    const texts = words.map(wordText);
    if (!this.worker) this._start();
    const id = this.next++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject, call: true });
      this.worker.postMessage({ id, words: texts, computeLimit: this.computeLimit, memLimit: this.memLimit });
    });
  }

  /// The commands of the interpreter in the worker as methods, as for
  /// Interp: each call returns a promise.
  get tcl() {
    this._tclProxy ??= commandProxy((words) => this.call(...words));
    return this._tclProxy;
  }

  /// Makes a new interpreter in the worker for the next eval(). The
  /// old one and its memory go away.
  reset() {
    if (this.worker) this.worker.postMessage({ reset: true });
  }

  /// Ends the worker. Each pending eval() resolves with
  /// { ok: false, result: "stopped" }, and each pending call() rejects
  /// with a TclError "stopped". The variables and procs go away.
  stop() {
    if (!this.worker) return;
    this.worker.terminate();
    this.worker = null;
    for (const p of this.pending.values()) {
      if (p.call) p.reject(new TclError("stopped"));
      else p.resolve({ ok: false, result: "stopped", output: "" });
    }
    this.pending.clear();
  }

  _fail(message) {
    this.worker?.terminate();
    this.worker = null;
    for (const p of this.pending.values()) p.reject(new Error(message));
    this.pending.clear();
  }
}

// The WASI imports of a package with no files: ENOSYS (52) for each
// call, except the clock, random bytes, and empty arguments and
// environment. `pkg.x` is the instance after instantiate().
// The init function of `load FILE ?PREFIX?`, by the rule of Tcl: with
// no prefix, the letters and underscores at the start of the file name,
// after "lib". The first letter is upper case and the rest lower case.
function initName(file, prefix) {
  let p = prefix;
  if (!p) {
    let tail = file.slice(file.lastIndexOf("/") + 1);
    if (tail.startsWith("lib")) tail = tail.slice(3);
    p = /^[A-Za-z_]*/.exec(tail)[0];
  }
  return p.charAt(0).toUpperCase() + p.slice(1).toLowerCase() + "_Init";
}

// The text of a double for a JavaScript command. A whole number keeps
// its ".0", as in Tcl.
// The text of the modified UTF-8 of Tcl, where U+0000 is C0 80.
function tclDecode(bytes) {
  if (!bytes.includes(0xc0)) return decoder.decode(bytes);
  const out = new Uint8Array(bytes.length);
  let n = 0;
  for (let i = 0; i < bytes.length; i++) {
    if (bytes[i] === 0xc0 && bytes[i + 1] === 0x80) {
      out[n++] = 0;
      i++;
    } else out[n++] = bytes[i];
  }
  return decoder.decode(out.subarray(0, n));
}

// The element `s` of the text of a Tcl list, quoted by the rules of
// value.appendElement in ztcl.
function tclElement(s, first) {
  if (s.length === 0) return "{}";
  let brace = (first && s[0] === "#") || s[0] === "{" || s[0] === '"';
  let escape = false, depth = 0, balanced = true;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === "{") depth++;
    else if (c === "}") { if (--depth < 0) balanced = false; }
    else if (c === "\\") {
      brace = true;
      if (i + 1 >= s.length || s[i + 1] === "\n") balanced = false;
      i++;
    } else if (" \t\n\r\v\f;$[".includes(c)) brace = true;
    else if (c === "]" || c === '"') escape = true;
  }
  if (depth !== 0) balanced = false;
  if (!brace && !escape && balanced) return s;
  if (balanced && (brace || !escape)) return "{" + s + "}";
  const names = { "\t": "\\t", "\n": "\\n", "\r": "\\r", "\v": "\\v", "\f": "\\f" };
  let out = "";
  for (const c of s) {
    if (c === "{" || c === "}") out += balanced ? c : "\\" + c;
    else if ("\\ ;\"$[]".includes(c)) out += "\\" + c;
    else out += names[c] ?? c;
  }
  return out;
}

function doubleText(d) {
  if (Number.isNaN(d)) return "NaN";
  if (!Number.isFinite(d)) return d > 0 ? "Inf" : "-Inf";
  const s = String(d);
  return /^-?\d+$/.test(s) ? s + ".0" : s;
}

function noWasi(pkg) {
  const mem = () => pkg.x.memory.buffer;
  const own = {
    clock_time_get: (id, prec, out) => {
      new DataView(mem()).setBigUint64(out, BigInt(Date.now()) * 1000000n, true);
      return 0;
    },
    random_get: (ptr, len) => {
      globalThis.crypto.getRandomValues(new Uint8Array(mem(), ptr, len));
      return 0;
    },
    args_sizes_get: (argc, size) => { new Uint32Array(mem(), argc, 1)[0] = 0; new Uint32Array(mem(), size, 1)[0] = 0; return 0; },
    environ_sizes_get: (n, size) => { new Uint32Array(mem(), n, 1)[0] = 0; new Uint32Array(mem(), size, 1)[0] = 0; return 0; },
    proc_exit: (code) => { throw new Error(`the package called proc_exit(${code})`); },
    // EBADF: the package has no preopened folders. The startup of the
    // C library stops at the first EBADF.
    fd_prestat_get: () => 8,
  };
  return new Proxy({}, { get: (_, name) => own[name] ?? (() => 52) });
}
