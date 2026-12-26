<!-- area: Platforms -->
- **Fix the build of ztcl for a target with no threads** (#2664): the queue of the DNS lookups called a function that WASI and a system with no kernel do not have.
