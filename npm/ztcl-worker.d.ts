// Types of ztcl-worker.mjs: the script that runs in a Web Worker.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
//
// The module has no exports. Load it as a module worker. WorkerInterp
// in the main entry does this for you. Use this entry only to make the
// worker yourself, for example with `new Worker(url, { type: "module" })`.
// The worker runs the messages in order.

/** The first message: the URL of `ztcl.wasm`. */
export interface InitMessage {
  init: string;
}

/** Runs a script. The limits apply to this script. */
export interface EvalMessage {
  id: number;
  script: string;
  computeLimit?: number | bigint | null;
  memLimit?: number | null;
}

/** Calls a command from its words, with no script text (`WorkerInterp.call`). */
export interface CallMessage {
  id: number;
  words: string[];
  computeLimit?: number | bigint | null;
  memLimit?: number | null;
}

/** Makes a new interpreter for the next script. */
export interface ResetMessage {
  reset: true;
}

/** A message to the worker. */
export type WorkerRequest = InitMessage | EvalMessage | CallMessage | ResetMessage;

/**
 * The answer to an {@link EvalMessage} or a {@link CallMessage}, with
 * the same `id`. The answer to a call that failed has the error code
 * and the trace.
 */
export type WorkerResponse =
  | { id: number; ok: boolean; result: string; output: string; memorySize: number; code?: string; info?: string }
  | { id: number; error: string };
