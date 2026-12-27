// The worker of WorkerInterp in ztcl.mjs. It holds one interpreter and
// runs one script, or one call of a command, for each message.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import { compile, Interp } from "./ztcl.mjs";

let module = null;
// The capabilities and the files of the interpreter (WorkerInterp).
let setup = {};
let interp = null;
// The id of the message that runs now. The text of each `puts` goes to
// the page at once, as a message with `chunk`: with ztcl-host.wasm at
// the time of the call, with ztcl.wasm when the script ends.
let running = 0;

async function current() {
  if (!interp) {
    interp = await Interp.create(await module, {
      allow: setup.allow ?? [],
      deny: setup.deny ?? [],
      files: setup.files ?? null,
      onOutput: (text) => self.postMessage({ id: running, chunk: text }),
    });
  }
  return interp;
}

// The messages run in order, because each one waits for the one before.
let queue = Promise.resolve();
self.onmessage = ({ data }) => {
  queue = queue.then(() => handle(data));
};

async function handle(data) {
  if (data.init) {
    module = compile(data.init);
    setup = data.setup ?? {};
    return;
  }
  if (data.reset) {
    interp?.close();
    interp = null;
    return;
  }
  try {
    const it = await current();
    running = data.id;
    it.computeLimit = data.computeLimit;
    if (data.memLimit != null) it.memLimit = data.memLimit;
    // A message with `words` is a call of Interp.call (ztcl#1516).
    const r = data.words ? it._callWords(data.words) : it.eval(data.script);
    // With `collect`, the files that the scripts wrote go back too.
    let files;
    if (data.collect) {
      files = {};
      for (const n of it.fileNames()) files[n] = it.readFile(n);
    }
    self.postMessage({ id: data.id, ...r, memorySize: it.memorySize, files }, files ? Object.values(files).map((b) => b.buffer) : []);
  } catch (e) {
    let error = String(e && e.message ? e.message : e);
    // The module stopped in the middle of a script, so its memory is not to be
    // trusted. The next message makes a new interpreter.
    if (interp && (e instanceof WebAssembly.RuntimeError || /call stack size|too much recursion/.test(error))) {
      interp = null;
      error += " (the interpreter crashed: the next script runs in a new one, with no variables of the old one)";
    }
    self.postMessage({ id: data.id, error });
  }
}
