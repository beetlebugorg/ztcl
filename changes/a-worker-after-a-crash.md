<!-- area: Fixes -->
- **Fix an interpreter of `web/ztcl.mjs` that went on after a crash of its module.** It is closed then, and no timer, listener, or microphone calls it again. `WorkerInterp` gives the next script a new interpreter, and the error of the crash names that.
