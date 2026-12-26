- **`coroutine` works on an Intel Mac.** `coroutine`, `yield`, and
  `yieldto` gave the error `coroutine is not available on this target` in
  the program for x86-64 macOS. The switch of the stacks is the one of
  x86-64 Linux, as both systems have the same calling convention.
