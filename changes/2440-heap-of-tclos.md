<!-- area: Platforms -->
- **The heap of TclOS gives a large block when there is room at its end** (#2440): a free piece at the end joins the unused memory after it. Before, such a request could fail with enough memory free. A block can also be aligned to more than 4 KB.
