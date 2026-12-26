<!-- area: Speed -->
- **file:** `file delete -force`, `file copy`, and `file mkdir` of a deep tree under a root folder take a time that grows with the number of folders. It grew with the square of the depth, and a tree of 2,040 levels took minutes on macOS (#2675).
