# References for the sorts of lsort

`src/listsort.zig`, the sorts of `lsort` (`src/more.zig`), uses these descriptions. ztcl has no code of them: the sort was written from the text.

## Timsort

Tim Peters, "listsort.txt", the description of the list sort of CPython: natural runs, the reverse of a strictly decreasing run, `minrun` and binary insertion, galloping with an adaptive `min_gallop`, and merges with a buffer of the shorter run. https://github.com/python/cpython/blob/main/Objects/listsort.txt

**License:** the text of a file of CPython (PSF License). ztcl copies no text and no code from it.

**How ztcl uses it:** the shape of `sort`: the runs, the insertion, the gallops before and in a merge, and the merges from the front and from the back.

## Powersort

J. Ian Munro and Sebastian Wild, "Nearly-Optimal Mergesorts: Fast, Practical Sorting Methods That Optimally Adapt to Existing Runs", ESA 2018, LIPIcs 112, 63:1–63:16. https://doi.org/10.4230/LIPIcs.ESA.2018.63

**License:** the paper (CC-BY 3.0). ztcl copies no text and no code from it.

**How ztcl uses it:** the merge policy: the power of the boundary of two runs from their midpoints, and the merge of each run of the stack with a greater power.
