- **The GPU memory limit of `ztcl::tensor` in a proc:** a loop in a proc that makes a GPU tensor in each pass keeps to the GPU memory limit in each build, the native build with the JIT included. Its test now runs in each build, not only in a build with the precise collector (#2333).
<!-- area: Modules -->
