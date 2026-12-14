# The text of the terminal kit and the line editor (ztcl#2423)

An audit of right-to-left text and of wide and combined characters in
the terminal kit `tui::` (`src/tui/`) and in the line editor of the
shell (`src/shell/`). Run on macOS arm64 at main 1cd2ef8b.

The strings of the audit:

| Name | Text | Clusters | Columns |
|---|---|---|---|
| Hebrew | `שלום עולם` | 9 | 9 |
| Arabic | `مرحبا بالعالم` | 13 | 13 |
| Mixed | `abc שלום 123 def` | 16 | 16 |
| East Asian | `日本語`, `한국어` | 3 | 6 |
| Emoji with a skin tone | `👍🏽` | 1 | 2 |
| Emoji sequence (ZWJ) | `👨‍👩‍👧` | 1 | 2 |
| Flag | `🇯🇵` | 1 | 2 |
| Emoji with VS16 | `☺️` | 1 | 2 |
| Combining accent | `e` + U+0301 | 1 | 1 |
| Devanagari conjunct | `क्षि` | 1 | 3 |

The clusters and the columns are those of `src/text/seg.zig`
(`graphemeEnd`, `clusterWidth`).

## The terminal kit

The kit has three widgets: `frame`, `label`, and `button`. None reads
text from the keyboard, so the rows of the cursor, the selection, the
keys, and a click to a column apply to the line editor only.

| Row | Before | After |
|---|---|---|
| A wide cluster | one cell, so the border of a frame moves one column to the right for each wide character | two cells: the cluster and a cell of width 0 after it (land/2423-tui-cells) |
| An emoji with a skin tone or a ZWJ sequence | one cell for each code point | one cell of two columns |
| A combining mark | a cell of its own after its base | in the cell of its base |
| A wide cluster at the right edge | half outside the widget | a space |
| A write over half of a wide cluster | not possible before | blanks the other half |
| The width of a label or a button (`textWidth`) | the count of code points | the columns of `seg.width` |
| `tui::snapshot` (the text copy) | one code point for each cell | each cluster once |
| `tui::snapshot -svg` | one run of text for each word, stretched to its columns | the same, with each wide or combined cluster in a text of its own across its columns |
| The output to a terminal (`flush`) | one code point for each cell | each cluster once; the cursor moves by its columns |
| Hebrew and Arabic | the cells in logical order, so a terminal with no bidi of its own shows the word reversed | the visual order of each line from `src/text/bidi.zig` (land/2423-tui-bidi) |

## The line editor of the shell

The editor has its own tables of clusters and widths in
`src/shell/text.zig`. It moves the cursor, deletes, and wraps by
clusters, and it gives each cluster the width of its first code point.

| Row | Result | Fix |
|---|---|---|
| Hebrew, Arabic, mixed | each cluster moves and deletes as one; Left and Right move in logical order; the line goes to the terminal in logical order, and the terminal does the bidi, if it has one | the order of the terminal stays (most terminals reorder a line themselves); a visual order in the editor is ztcl#2426 |
| East Asian | 2 columns, the cursor and the wrap correct | none |
| Emoji with a skin tone, ZWJ sequence | 1 cluster of 2 columns | none |
| Flag | 2 clusters of 1 column: Left stops inside the flag, and Backspace deletes half of it | the clusters of `seg.zig` (land/2423-shell-seg) |
| Emoji with VS16 (`☺️`) | 1 column, so the cursor is one column off after it | the widths of `seg.zig` |
| Combining accent | 1 cluster of 1 column | none |
| Devanagari conjunct | 4 clusters of 4 columns: Left stops inside the conjunct | the clusters of `seg.zig` |
| Home, End | the start and the end of the logical line | none |
| Up and Down in a text of more than one line | `atColumn` keeps the column by the widths of the clusters | follows the widths of `seg.zig` |
| Copy | the bytes of the buffer, in logical order | none |
