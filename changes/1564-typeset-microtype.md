<!-- area: Modules -->
- **`ztcl::typeset` breaks lines with margin kerning and font expansion** (#1564): the line breaker counts the protrusion of a period, a comma, a hyphen, or a quote into the margin, and a stretch and a shrink of 2% of each word of the text font, so the breaks take them into account. The style key `expansion` sets the share, and 0 turns it off.
