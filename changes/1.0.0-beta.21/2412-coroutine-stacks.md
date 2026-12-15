<!-- area: Core -->
- **coroutine:** an ended coroutine no longer keeps memory (#2412). The
  scan of a stack kept the next stack, and the free lists of frames and
  cells kept the old locals of ended calls. 200 ended coroutines that
  build a large dict now leave 15 MB live, not 131 MB.
