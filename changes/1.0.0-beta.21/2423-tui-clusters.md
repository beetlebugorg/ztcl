- **`ztcl::tui` with wide and combined characters:** a cell holds a grapheme cluster, and a wide cluster, such as a Han character or an emoji, fills two columns, so a frame keeps its border in place. A combining mark goes into the cell of its letter. `tui::snapshot` and its picture give each cluster once (#2423).
<!-- area: Modules -->
