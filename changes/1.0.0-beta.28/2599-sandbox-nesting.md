<!-- area: Core -->
- **Calls back and forth between a parent and a child count each level once** (#2599). The count doubled at each call back, so 8 levels gave `too many nested evaluations`, and a high recursion limit ended the host program.
