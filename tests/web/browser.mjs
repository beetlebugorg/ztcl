// A headless Chromium and a server of files, for the tests of tests/web/
// that need a page. Set CHROME to the browser and PLAYWRIGHT_CORE to the
// folder of playwright-core. With no PLAYWRIGHT_CORE, `launch` installs
// playwright-core in the work folder of the test.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import fs from "node:fs";
import path from "node:path";
import net from "node:net";
import { execFileSync, spawn } from "node:child_process";
import { createRequire } from "node:module";

async function freePort() {
  return new Promise((resolve) => {
    const s = net.createServer().listen(0, "127.0.0.1", () => {
      const { port } = s.address();
      s.close(() => resolve(port));
    });
  });
}

async function waitFor(url) {
  for (let i = 0; i < 100; i++) {
    try {
      await fetch(url);
      return;
    } catch {
      await new Promise((r) => setTimeout(r, 100));
    }
  }
  throw new Error(`the server at ${url} did not start`);
}

// A static server on 127.0.0.1. With `isolate`, it sends the headers
// that make a page cross-origin isolated.
export async function serve(dir, isolate, servers) {
  const port = await freePort();
  const headers = isolate
    ? `self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")`
    : "pass";
  const code = `import http.server as h, functools, sys
class H(h.SimpleHTTPRequestHandler):
    extensions_map = {**h.SimpleHTTPRequestHandler.extensions_map, ".mjs": "text/javascript", ".wasm": "application/wasm"}
    def log_message(self, *a):
        pass
    def end_headers(self):
        ${headers}
        super().end_headers()
h.ThreadingHTTPServer(("127.0.0.1", ${port}), functools.partial(H, directory=sys.argv[1])).serve_forever()`;
  servers.push(spawn("python3", ["-I", "-c", code, dir], { stdio: "ignore" }));
  await waitFor(`http://127.0.0.1:${port}/`);
  return `http://127.0.0.1:${port}`;
}

let playwright = null;
function chromium(work) {
  if (!playwright) {
    // Node turns on its compile cache in npm and in playwright-core, which
    // write to TMPDIR/node-compile-cache unless NODE_COMPILE_CACHE names a
    // folder. Set it before npm runs: the folder of the run holds it, and
    // goes at the end (ztcl#1460).
    process.env.NODE_COMPILE_CACHE = path.join(work, "node-compile-cache");
    let from = process.env.PLAYWRIGHT_CORE;
    if (!from) {
      const dir = path.join(work, "playwright");
      fs.mkdirSync(dir);
      fs.writeFileSync(path.join(dir, "package.json"), "{}");
      execFileSync("npm", ["install", "--no-audit", "--no-fund", "--loglevel=error", "playwright-core@^1.50.0"], { cwd: dir, stdio: "inherit" });
      from = path.join(dir, "node_modules/playwright-core");
    }
    playwright = createRequire(import.meta.url)(path.resolve(from));
  }
  return playwright.chromium;
}

export function launch(work) {
  const chrome = process.env.CHROME || ["/usr/bin/chromium", "/usr/bin/google-chrome", "/usr/bin/chromium-browser"].find((p) => fs.existsSync(p));
  return chromium(work).launch({ executablePath: chrome });
}
