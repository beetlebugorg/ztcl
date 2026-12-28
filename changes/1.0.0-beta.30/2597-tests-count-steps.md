<!-- area: Tools -->
- **Four unit tests no longer fail on a busy computer** (#2597). Two tests of `ztcl::websocket`, one of `http`, and one of `namespace` gave up after a fixed time or counted the bytes that the kernel holds. They count their own steps and their own queue now.
