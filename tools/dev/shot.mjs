// SPDX-License-Identifier: BSD-2-Clause
//
// A picture of a page in a browser test, for the dev panel
// (docs/dev/dev-tool.md). When DEV_SHOTS names a folder, devShot writes a
// PNG of the page there and prints the record `##dev shot PATH TITLE`,
// which a run of ./dev check reads. With no DEV_SHOTS, it does nothing.

import { writeFileSync } from "node:fs";
import path from "node:path";

export async function devShot(send, title) {
  const dir = process.env.DEV_SHOTS;
  if (!dir) return;
  const { result } = await send("Page.captureScreenshot", { format: "png" });
  const file = path.join(dir, title.replace(/[^A-Za-z0-9._-]+/g, "-") + ".png");
  writeFileSync(file, Buffer.from(result.data, "base64"));
  console.log(`##dev shot ${file} {${title.replace(/[{}\\]/g, "")}}`);
}
