- **`ztcl::wasm` folders in a root on Windows (#2357):** a module with the WASI option `dirs {/ .}` opens files in a root folder with the path rules of Windows. Before, each open of a file at the top of the root gave ENOTCAPABLE. `ztcl build` names the files of a finding with `/` on Windows too, such as `rust/src/main.rs`.
<!-- area: Platforms -->
