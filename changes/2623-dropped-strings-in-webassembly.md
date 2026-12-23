<!-- area: Fixes -->
- **WebAssembly gives back large values next to a big dict or array**
  (#2623): ztcl keeps a hash of each key of a dict and of each name of an
  array. In WebAssembly such a hash could look like the address of a large
  string, and the string stayed in memory after the script dropped it. A
  page that ran for a long time used more and more memory.
